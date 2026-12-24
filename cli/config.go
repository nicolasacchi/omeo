package main

import (
	"encoding/json"
	"errors"
	"io/fs"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

const defaultURL = "https://homeo.scc.im"

type config struct {
	URL   string `json:"url"`
	Token string `json:"token"`
}

func (a *app) configPath() (string, error) {
	dir := a.getenv("XDG_CONFIG_HOME")
	// The XDG specification says to ignore a relative path.
	if !filepath.IsAbs(dir) {
		home := a.getenv("HOME")
		if home == "" {
			return "", usageError("neither XDG_CONFIG_HOME nor HOME is set: use REMEDIUM_URL and REMEDIUM_TOKEN instead of a config file")
		}
		dir = filepath.Join(home, ".config")
	}
	return filepath.Join(dir, "remedium", "config.json"), nil
}

// loadConfig returns the zero config when there is no file.
func (a *app) loadConfig() (config, error) {
	var cfg config
	path, err := a.configPath()
	if err != nil {
		return cfg, err
	}
	raw, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return cfg, nil
	}
	if err != nil {
		return cfg, usageError("cannot read the config file: %v", err)
	}
	if json.Unmarshal(raw, &cfg) != nil {
		return cfg, usageError("%s is not valid JSON: run `remedium logout`, then `remedium login`", path)
	}
	return cfg, nil
}

// saveConfig replaces the file in one step, and never leaves the token readable by others.
func (a *app) saveConfig(cfg config) (string, error) {
	path, err := a.configPath()
	if err != nil {
		return "", err
	}
	fail := func(err error) (string, error) {
		return "", serverError("config", "cannot save the config file: %v", err)
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fail(err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return fail(err)
	}
	raw, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return fail(err)
	}
	// CreateTemp makes the file with mode 0600.
	tmp, err := os.CreateTemp(dir, ".config-*")
	if err != nil {
		return fail(err)
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(append(raw, '\n'))
	if err = errors.Join(err, tmp.Close()); err != nil {
		return fail(err)
	}
	if err := os.Rename(tmp.Name(), path); err != nil {
		return fail(err)
	}
	return path, nil
}

// settings are the address and token in force: the environment, then the config file, then the default address.
func (a *app) settings() (config, error) {
	env := config{URL: strings.TrimSpace(a.getenv("REMEDIUM_URL")), Token: strings.TrimSpace(a.getenv("REMEDIUM_TOKEN"))}
	cfg := env
	if env.URL == "" || env.Token == "" {
		file, err := a.loadConfig()
		if err != nil && env.Token == "" {
			return cfg, err
		}
		if cfg.URL == "" {
			cfg.URL = file.URL
		}
		if cfg.Token == "" {
			cfg.Token = file.Token
		}
	}
	if cfg.URL == "" {
		cfg.URL = defaultURL
	}
	base, err := normalizeURL(cfg.URL)
	cfg.URL = base
	return cfg, err
}

// validToken says whether the token can go into a request. How it looks is not checked: agent platforms hand out
// surrogates and put the real token in on the way.
func validToken(token string) bool {
	return token != "" && !strings.ContainsFunc(token, func(r rune) bool { return r <= ' ' || r > '~' })
}

// normalizeURL accepts the address of the app, with or without /api/v1, and refuses one that would send the token in clear.
func normalizeURL(raw string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || (u.Scheme != "https" && u.Scheme != "http") {
		return "", usageError("the server address must look like %s", defaultURL)
	}
	if u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return "", usageError("the server address takes no user, query or fragment")
	}
	if u.Scheme == "http" && !isLoopback(u.Hostname()) {
		return "", usageError("refusing http:// for %s: the token would travel unencrypted. Use https://", u.Hostname())
	}
	path := strings.TrimSuffix(strings.TrimRight(u.EscapedPath(), "/"), "/api/v1")
	return u.Scheme + "://" + u.Host + path, nil
}

func isLoopback(host string) bool {
	return host == "localhost" || net.ParseIP(host).IsLoopback()
}
