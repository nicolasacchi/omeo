require "test_helper"

class CliReleaseTest < ActiveSupport::TestCase
  setup do
    @directory = Pathname(Dir.mktmpdir)
    @previous = CliRelease.current
  end

  teardown do
    CliRelease.current = @previous
    @directory.rmtree
  end

  test "knows its version and the checksum of every platform" do
    @directory.join("VERSION").write("0123456789ab\n")
    @directory.join("SHA256SUMS").write(<<~SUMS)
      #{"a" * 64}  remedium-0123456789ab-linux-amd64
      #{"b" * 64}  remedium-0123456789ab-darwin-arm64
    SUMS

    CliRelease.current = CliRelease.load_from(@directory)

    assert_equal "0123456789ab", CliRelease.version
    assert_equal({ "linux-amd64" => "a" * 64, "darwin-arm64" => "b" * 64 }, CliRelease.current.checksums)
  end

  test "there is no release until the build has finished" do
    @directory.join("SHA256SUMS").write("#{"a" * 64}  remedium-0123456789ab-linux-amd64\n")

    CliRelease.current = CliRelease.load_from(@directory)

    assert_nil CliRelease.version
  end

  test "the install command needs only the app's own address" do
    assert_equal "curl -fsSL https://remedy.example/cli/install.sh | sh", CliRelease.install_command("https://remedy.example")
  end
end
