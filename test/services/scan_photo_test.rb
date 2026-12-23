require "test_helper"

class ScanPhotoTest < ActiveSupport::TestCase
  RED = [ 255, 0, 0 ].freeze
  GREEN = [ 0, 255, 0 ].freeze
  BLUE = [ 0, 0, 255 ].freeze
  WHITE = [ 255, 255, 255 ].freeze

  test "cuts out the region given as left, top, width, height" do
    photo = quadrants.jpegsave_buffer(Q: 95)

    { "0,0,0.5,0.5" => RED, "0.5,0,0.5,0.5" => GREEN, "0,0.5,0.5,0.5" => BLUE, "0.5,0.5,0.5,0.5" => WHITE }.each do |region, color|
      assert_equal [ color ], corner_colors(render(photo, region: region)).uniq, region
    end
    assert_equal [ RED, GREEN, BLUE, WHITE ], corner_colors(render(photo, region: "0.25,0.25,0.5,0.5"))
    assert_equal [ RED, RED, BLUE, BLUE ], corner_colors(render(photo, region: ".125,0,.25,1"))
  end

  test "a region of a photo turned by EXIF refers to its upright form" do
    stored = quadrants.rot(:d270).mutate { |image| image.set_type!(GObject::GINT_TYPE, "orientation", 6) }
    photo = stored.jpegsave_buffer(Q: 95)

    whole = render(photo, region: "0,0,1,1")
    assert_equal [ 800, 400 ], whole.size
    assert_equal [ RED, GREEN, BLUE, WHITE ], corner_colors(whole)
    refute_includes whole.get_fields, "exif-data"
    assert_equal [ GREEN ], corner_colors(render(photo, region: "0.5,0,0.5,0.5")).uniq
  end

  test "rotates clockwise" do
    photo = quadrants.jpegsave_buffer(Q: 95)

    { "0" => [ RED, GREEN, BLUE, WHITE ], "90" => [ BLUE, RED, WHITE, GREEN ],
      "180" => [ WHITE, BLUE, GREEN, RED ], "270" => [ GREEN, WHITE, RED, BLUE ] }.each do |degrees, colors|
      assert_equal colors, corner_colors(render(photo, rotate: degrees)), degrees
    end
    assert_equal [ 400, 800 ], render(photo, rotate: "90").size
  end

  test "rotates after cropping" do
    photo = quadrants.jpegsave_buffer(Q: 95)
    top_half = render(photo, region: "0,0,1,0.5", rotate: "90")

    assert_equal [ 200, 800 ], top_half.size
    assert_equal [ RED, RED, GREEN, GREEN ], corner_colors(top_half)
  end

  test "keeps detail that the photo shrunk to 1600 px has lost" do
    # Black and white lines, one pixel wide each.
    lines = Vips::Image.xyz(4000, 3000)[0].%(2).*(255).cast(:uchar)
    photo = lines.jpegsave_buffer(Q: 95)

    shrunk = Vips::Image.thumbnail_buffer(photo, 1600)
    assert_operator shrunk.crop(400, 400, 160, 160).deviate, :<, 30
    close_up = render(photo, region: "0.25,0.25,0.1,0.1")
    assert_equal [ 1600, 1200 ], close_up.size
    assert_operator close_up.deviate, :>, 80
  end

  test "brings the longest side to 1600 px, enlarging at most 4 times" do
    photo = Vips::Image.black(4000, 2000).jpegsave_buffer

    assert_equal [ 1600, 800 ], render(photo, region: "0,0,1,1").size
    assert_equal [ 1600, 800 ], render(photo, region: "0.5,0.5,0.2,0.2").size
    assert_equal [ 400, 160 ], render(photo, region: "0.5,0.5,0.025,0.02").size
  end

  test "reads PNG and WEBP too" do
    [ quadrants.pngsave_buffer, quadrants.webpsave_buffer(lossless: true) ].each do |photo|
      assert_equal [ GREEN ], corner_colors(render(photo, region: "0.5,0,0.5,0.5")).uniq
    end
  end

  test "a region may exceed the photo by a rounding error only" do
    photo = quadrants.jpegsave_buffer

    assert_equal [ 560, 400 ], render(photo, region: "0.3,0,0.7000001,1").size
    assert_invalid(:region) { ScanPhoto.new(region: "0.3,0,0.71,1") }
    assert_invalid(:region) { ScanPhoto.new(region: "0,0.3,1,0.71") }
  end

  test "refuses a region that is not four usable decimals" do
    [ "", "0.1", "0,0,1", "0,0,1,1,1", "0,0,1,1,", ",0,1,1", "a,0,1,1", "NaN,0,1,1", "0,0,Infinity,1", "0,0,1e0,1", "0,0,1,1\n",
      "0x0,0,1,1", "0,0,1.,1", "-0.1,0,1,1", "0,0,-1,1", "0,0,0,1", "0,0,1,0.0", "1.5,0,0.1,0.1", "0,0,#{"9" * 400},1",
      [ "0", "0", "1", "1" ], { "left" => "0" } ].each do |region|
      assert_invalid(:region, region.inspect) { ScanPhoto.new(region: region) }
    end
  end

  test "refuses a region of only a few pixels" do
    photo = quadrants.jpegsave_buffer # 200 x 100

    [ "0.5,0.5,0.01,0.5", "0.5,0.5,0.5,0.01", "1,0,0.0005,1" ].each do |region|
      assert_invalid(:region, region) { render(photo, region: region) }
    end
  end

  test "refuses a rotation other than a quarter turn" do
    [ "", "45", "-90", "360", "90.0", "left", [ "90" ], { "by" => "90" } ].each do |rotate|
      assert_invalid(:rotate, rotate.inspect) { ScanPhoto.new(rotate: rotate) }
    end
  end

  test "refuses a small file that would decode to hundreds of megabytes" do
    photo = Vips::Image.black(15_000, 15_000).jpegsave_buffer(Q: 20)

    assert_operator photo.bytesize, :<, ScanSession::MAX_IMAGE_BYTES
    assert_invalid(:image) { render(photo, region: "0,0,0.1,0.1") }
  end

  private

  # 200 x 100: red and green above blue and white.
  def quadrants
    red, green, blue, white = [ RED, GREEN, BLUE, WHITE ].map do |color|
      Vips::Image.black(100, 50).new_from_image(color).copy(interpretation: :srgb)
    end
    red.join(green, :horizontal).join(blue.join(white, :horizontal), :vertical)
  end

  def render(photo, **options)
    Vips::Image.new_from_buffer(ScanPhoto.new(**options).render(photo), "")
  end

  # Top left, top right, bottom left, bottom right; free of JPEG noise.
  def corner_colors(image)
    [ 0.1, 0.9 ].product([ 0.1, 0.9 ]).map do |y, x|
      image.getpoint((x * image.width).to_i, (y * image.height).to_i).map { |value| value > 127 ? 255 : 0 }
    end
  end

  def assert_invalid(field, message = nil, &block)
    assert_equal field, assert_raises(ScanPhoto::Invalid, *message, &block).field, message
  end
end
