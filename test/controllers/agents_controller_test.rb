require "test_helper"
require "open3"

class AgentsControllerTest < ActionDispatch::IntegrationTest
  VERSION = "0123456789ab"
  PLATFORMS = %w[linux-amd64 linux-arm64 darwin-amd64 darwin-arm64].freeze

  setup do
    @directory = Pathname(Dir.mktmpdir)
    @previous_release = CliRelease.current
    CliRelease.current = build_release
    https!
    host! "remedy.example"
  end

  teardown do
    CliRelease.current = @previous_release
    @directory.rmtree
  end

  test "the installer carries the requested address and the checksum of every platform" do
    get "/cli/install.sh"

    assert_response :success
    assert_equal "text/x-shellscript", response.media_type
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_includes response.body, "base_url=https://remedy.example\n"
    PLATFORMS.each do |platform|
      assert_includes response.body, "#{platform}) expected=#{Digest::SHA256.hexdigest(program(platform))} ;;"
    end
  end

  test "neither page starts a session" do
    [ "/cli/install.sh", "/llms.txt" ].each do |path|
      get path
      assert_response :success
      assert_nil response.headers["Set-Cookie"], path
    end
  end

  test "without a release the installer is not found, in plain text" do
    CliRelease.current = nil

    get "/cli/install.sh"

    assert_response :not_found
    assert_equal "text/plain", response.media_type
    assert_match(/no build/, response.body)
  end

  test "the script installs the program of the machine it runs on" do
    { %w[Linux x86_64] => "linux-amd64", %w[Darwin arm64] => "darwin-arm64" }.each do |(system, machine), platform|
      output, status = run_installer(installer, system: system, machine: machine)

      assert_predicate status, :success?, output
      assert_equal "https://remedy.example/cli/remedium-#{VERSION}-#{platform}?#{Digest::SHA256.hexdigest(program(platform))}",
        @directory.join("requested").read.strip
      assert_equal program(platform), installed.read
      assert_equal 0o755, installed.stat.mode & 0o777
      assert_equal [ installed ], installed.dirname.children, "nothing else is left behind"
      assert_includes output, VERSION
      assert_includes output, "remedium login --url https://remedy.example"
      assert_includes output, "#{installed.dirname} is not in your PATH"
    end
  end

  test "the script installs where REMEDIUM_BIN_DIR says" do
    tools = @directory.join("my tools").tap(&:mkpath)

    output, status = run_installer(installer, "REMEDIUM_BIN_DIR" => tools.to_s, "PATH" => "#{stubs}:#{tools}:#{ENV["PATH"]}")

    assert_predicate status, :success?, output
    assert_equal program("linux-amd64"), tools.join("remedium").read
    assert_not_includes output, "not in your PATH"
  end

  test "a download with the wrong checksum leaves the installed program alone" do
    installed.dirname.mkpath
    installed.write("the program from before")
    script = installer
    @directory.join("release", "remedium-#{VERSION}-linux-amd64").write("something else")

    output, status = run_installer(script)

    assert_not_predicate status, :success?
    assert_match(/wrong SHA-256/, output)
    assert_equal "the program from before", installed.read
    assert_equal [ installed ], installed.dirname.children
  end

  test "an unknown machine is refused before anything is written" do
    output, status = run_installer(installer, machine: "riscv64")

    assert_not_predicate status, :success?
    assert_match(/riscv64/, output)
    assert_not_predicate installed.dirname, :exist?
  end

  test "a script that was cut off installs nothing" do
    script = installer

    [ script.length / 2, script.rindex("main") ].each do |length|
      run_installer(script.first(length))
      assert_not_predicate installed.dirname, :exist?
    end
  end

  test "llms.txt says how to begin" do
    get "/llms.txt"

    assert_response :success
    assert_equal "text/plain", response.media_type
    assert_includes response.body, "curl -fsSL https://remedy.example/cli/install.sh | sh"
    assert_includes response.body, "remedium guide"
    assert_includes response.body, "https://remedy.example/api/v1"
    assert_includes response.body, "doc/api.md"
  end

  test "llms.txt offers no installer this server does not have" do
    CliRelease.current = nil

    get "/llms.txt"

    assert_response :success
    assert_not_includes response.body, "install.sh"
    assert_includes response.body, "https://remedy.example/api/v1"
  end

  private

  def program(platform) = "the program for #{platform}\n"

  def build_release
    release = @directory.join("release").tap(&:mkpath)
    sums = PLATFORMS.map do |platform|
      file = "remedium-#{VERSION}-#{platform}"
      release.join(file).write(program(platform))
      "#{Digest::SHA256.hexdigest(program(platform))}  #{file}\n"
    end
    release.join("SHA256SUMS").write(sums.join)
    release.join("VERSION").write("#{VERSION}\n")
    CliRelease.load_from(release)
  end

  def installer
    get "/cli/install.sh"
    response.body
  end

  def installed = @directory.join("home/.local/bin/remedium")

  # Runs the script as `curl ... | sh` does, on the machine that `uname` names
  # and with a `curl` that takes its files from the release.
  def run_installer(script, system: "Linux", machine: "x86_64", **env)
    stub_command "uname", <<~SH
      case $1 in -s) echo #{system} ;; -m) echo #{machine} ;; esac
    SH
    stub_command "curl", <<~SH
      [ "$1 $2" = "-fsSL -o" ] || exit 2
      echo "$4" >"#{@directory}/requested"
      file=${4##*/}
      cat "#{@directory}/release/${file%%[?]*}" >"$3"
    SH

    env = { "HOME" => @directory.join("home").to_s, "PATH" => "#{stubs}:#{ENV["PATH"]}", "REMEDIUM_BIN_DIR" => nil }.merge(env)
    Open3.capture2e(env, "sh", stdin_data: script)
  end

  def stubs = @directory.join("stubs")

  def stub_command(name, body)
    stubs.mkpath
    stubs.join(name).write("#!/bin/sh\n#{body}")
    stubs.join(name).chmod(0o755)
  end
end
