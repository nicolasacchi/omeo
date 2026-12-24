# The builds of the `remedium` CLI that this app offers for download, as
# `bin/build-cli --release` left them in public/cli. The Docker image has them, a
# development checkout normally doesn't.
class CliRelease
  # { "linux-amd64" => SHA-256 of remedium-<version>-linux-amd64, ... }
  attr_reader :version, :checksums

  class << self
    # Tests set a release of their own, or nil for none.
    attr_writer :current

    # Read once per process: a release only changes together with the app.
    def current
      @current = load_from(Rails.public_path.join("cli")) unless defined?(@current)
      @current
    end

    # nil without a complete release: VERSION is written last.
    def load_from(directory)
      new(directory) if directory.join("VERSION").file?
    end

    def version = current&.version

    def install_command(base_url) = "curl -fsSL #{base_url}/cli/install.sh | sh"
  end

  def initialize(directory)
    @version = directory.join("VERSION").read.strip
    @checksums = directory.join("SHA256SUMS").readlines.to_h do |line|
      checksum, file = line.split
      [ file.delete_prefix("remedium-#{version}-"), checksum ]
    end
  end
end
