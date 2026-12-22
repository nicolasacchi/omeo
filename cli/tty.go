//go:build linux || darwin

package main

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"unsafe"
)

func termios(f *os.File, op uintptr, t *syscall.Termios) error {
	if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), op, uintptr(unsafe.Pointer(t))); errno != 0 {
		return errno
	}
	return nil
}

func isTerminal(f *os.File) bool {
	var t syscall.Termios
	return termios(f, getTermios, &t) == nil
}

// readHidden asks for a line on the terminal without echoing it.
func readHidden(in *os.File, prompt string) (string, error) {
	var before syscall.Termios
	if err := termios(in, getTermios, &before); err != nil {
		return "", err
	}
	hidden := before
	hidden.Lflag &^= syscall.ECHO
	if err := termios(in, setTermios, &hidden); err != nil {
		return "", err
	}
	restore := func() { termios(in, setTermios, &before) }
	defer restore()

	// Ctrl-C at the prompt must not leave the shell without echo.
	interrupted := make(chan os.Signal, 1)
	signal.Notify(interrupted, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(interrupted)
	go func() {
		<-interrupted
		restore()
		fmt.Fprintln(os.Stderr)
		os.Exit(130)
	}()

	fmt.Fprint(os.Stderr, prompt)
	line, err := bufio.NewReader(in).ReadString('\n')
	fmt.Fprintln(os.Stderr)
	if errors.Is(err, io.EOF) {
		err = nil
	}
	return strings.TrimSpace(line), err
}
