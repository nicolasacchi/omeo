# A close-up of a scan's photo: a region of the ORIGINAL file, enlarged and
# turned until a small label can be read.
class ScanPhoto
  class Invalid < StandardError
    attr_reader :field

    def initialize(field, message)
      @field = field
      super(message)
    end
  end

  class TooLarge < Invalid
    def initialize = super(:image, "is too large to be cropped or rotated")
  end

  OUTPUT_DIMENSION = 1600
  # Beyond this, enlarging adds blur and no detail.
  MAX_ENLARGEMENT = 4
  # Keeps every pixel of phone photos up to 24 megapixels (5712 x 4284).
  WORKING_DIMENSION = 6000
  # Interlaced PNG, progressive JPEG and HEIC are decoded whole whatever size
  # is asked for, so shrink-on-load alone does not bound the memory.
  MAX_DECODED_BYTES = 200.megabytes
  MIN_REGION_PIXELS = 8
  JPEG_QUALITY = 90
  DECIMAL = /\A\d*\.?\d+\z/
  # Fractions rounded to three decimals may add up to slightly more than 1.
  ROUNDING = 0.001
  ROTATIONS = %w[0 90 180 270].freeze

  # Raises TooLarge for a photo that must not be decoded at any size. Reads only
  # its header. Raises Vips::Error when even that is unreadable.
  def self.check_size!(bytes)
    header = Vips::Image.new_from_buffer(bytes, "", access: :sequential)
    decoded_bytes = header.width * header.height * header.bands * (header.format == :uchar ? 1 : 2)
    raise TooLarge if decoded_bytes > MAX_DECODED_BYTES
  end

  # Remembered on the blob, because pages ask for every photo they show. An
  # unreadable or missing file is not too large: decoding it just fails.
  def self.too_large?(blob)
    blob.metadata.fetch("too_large") do
      too_large = begin
        check_size!(blob.download)
        false
      rescue TooLarge
        true
      rescue Vips::Error, ActiveStorage::FileNotFoundError
        false
      end
      # Without callbacks: they would touch the scan, whose age the reaper checks.
      blob.update_columns(metadata: blob.metadata.merge("too_large" => too_large))
      too_large
    end
  end

  # region: "left,top,width,height" as fractions of the upright photo.
  # rotate: degrees clockwise, applied to the region. Raises Invalid.
  def initialize(region: nil, rotate: nil)
    @region = parse_region(region.to_s) unless region.nil?
    @rotate = rotate.nil? ? "0" : rotate.to_s
    raise Invalid.new(:rotate, "must be one of #{ROTATIONS.join(", ")}") unless ROTATIONS.include?(@rotate)
  end

  # The close-up as a JPEG. Raises Vips::Error when the photo can't be decoded.
  def render(bytes)
    photo = decode(bytes)
    photo = crop(photo) if @region
    scale = [ OUTPUT_DIMENSION.fdiv([ photo.width, photo.height ].max), MAX_ENLARGEMENT ].min

    # The photo is decoded top to bottom, but turning it needs random access.
    photo.resize(scale).copy_memory.rot(:"d#{@rotate}").jpegsave_buffer(Q: JPEG_QUALITY, strip: true)
  end

  private

  def parse_region(region)
    parts = region.split(",", -1)
    unless parts.size == 4 && parts.all?(DECIMAL)
      raise Invalid.new(:region, "must be four decimals from 0 to 1: left,top,width,height")
    end

    left, top, width, height = parts.map(&:to_f)
    raise Invalid.new(:region, "must have a width and a height above 0") if width.zero? || height.zero?
    if [ left + width, top + height ].max > 1 + ROUNDING
      raise Invalid.new(:region, "must lie inside the photo: left + width and top + height can't exceed 1")
    end

    [ left, top, width, height ]
  end

  # Upright, because thumbnail_buffer applies the EXIF orientation.
  def decode(bytes)
    self.class.check_size!(bytes)
    Vips::Image.thumbnail_buffer(bytes, WORKING_DIMENSION, height: WORKING_DIMENSION, size: :down)
  end

  def crop(photo)
    left, top, width, height = @region
    x, right = [ left, left + width ].map { |fraction| (fraction * photo.width).round.clamp(0, photo.width) }
    y, bottom = [ top, top + height ].map { |fraction| (fraction * photo.height).round.clamp(0, photo.height) }
    if [ right - x, bottom - y ].min < MIN_REGION_PIXELS
      raise Invalid.new(:region, "must cover at least #{MIN_REGION_PIXELS} x #{MIN_REGION_PIXELS} pixels of the photo")
    end

    photo.crop(x, y, right - x, bottom - y)
  end
end
