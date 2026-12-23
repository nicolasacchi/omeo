require "test_helper"
require "api_test_helper"

class Api::V1::ScanImagesTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  # Left half black, right half white. Lazy: libvips must not start before the
  # parallel workers fork.
  def self.jpeg
    @jpeg ||= begin
      black = Vips::Image.black(1000, 1000)
      black.join(black.invert, :horizontal).jpegsave_buffer(Q: 90)
    end
  end

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @scan = scan_sessions(:pending_scan)
  end

  teardown { Rails.cache = @original_cache }

  test "the photo is a private inline JPEG of at most 1600 px" do
    attach_photo(@scan)
    api :get, "/scans/#{@scan.id}/image"
    assert_private_jpeg
    assert_equal [ 1600, 800 ], photo.size
  end

  test "a close-up shows the region, turned" do
    attach_photo(@scan)
    api :get, "/scans/#{@scan.id}/image", params: { region: "0.4,0,0.2,0.1", rotate: 90 }
    assert_private_jpeg
    assert_equal [ 400, 1600 ], photo.size
    assert_operator photo.getpoint(200, 100).first, :<, 10
    assert_operator photo.getpoint(200, 1500).first, :>, 245
  end

  test "rotate works without a region" do
    attach_photo(@scan)
    api :get, "/scans/#{@scan.id}/image", params: { rotate: 270 }
    assert_response :success
    assert_equal [ 800, 1600 ], photo.size
    assert_operator photo.getpoint(400, 100).first, :>, 245
  end

  test "invalid parameters name the field" do
    attach_photo(@scan)
    [
      [ { region: "0,0,1" }, "region" ],
      [ { region: "" }, "region" ],
      [ { region: "0,0,NaN,1" }, "region" ],
      [ { region: "0.5,0,0.6,1" }, "region" ],
      [ { region: "0,0,0.001,0.001" }, "region" ],
      [ { region: [ "0", "0", "1", "1" ] }, "region" ],
      [ { region: { left: "0" } }, "region" ],
      [ { rotate: 45 }, "rotate" ],
      [ { rotate: "" }, "rotate" ],
      [ { rotate: [ 90 ] }, "rotate" ],
      [ { rotate: { by: 90 } }, "rotate" ],
      [ { region: "0,0,1,1", rotate: "left" }, "rotate" ]
    ].each do |params, field|
      api :get, "/scans/#{@scan.id}/image", params: params
      assert_response :unprocessable_entity, params.inspect
      assert_equal "validation_failed", error["code"]
      assert_equal [ field ], error["details"].keys, params.inspect
    end
  end

  test "404 without a photo, and without a readable one" do
    [ {}, { region: "0,0,1,1" } ].each do |params|
      api :get, "/scans/#{@scan.id}/image", params: params
      assert_response :not_found
      assert_equal "This scan has no photo.", error["message"]
    end

    @scan.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
    [ {}, { region: "0,0,1,1" } ].each do |params|
      api :get, "/scans/#{@scan.id}/image", params: params
      assert_response :not_found
      assert_equal "The photo of this scan can't be decoded.", error["message"]
    end
  end

  test "a photo that would decode to hundreds of megabytes is not decoded" do
    huge = Vips::Image.black(15_000, 15_000).jpegsave_buffer(Q: 20)
    @scan.image.attach(io: StringIO.new(huge), filename: "huge.jpg", content_type: "image/jpeg")

    2.times do
      api :get, "/scans/#{@scan.id}/image"
      assert_response :not_found
      assert_equal "The photo of this scan can't be decoded.", error["message"]
    end
    api :get, "/scans/#{@scan.id}/image", params: { rotate: 90 }
    assert_response :unprocessable_entity
    assert_equal [ "image" ], error["details"].keys
  end

  test "another family's photo is not found" do
    foreign = scan_sessions(:bianchi_scan)
    attach_photo(foreign)
    [ {}, { region: "0,0,1,1" }, { rotate: 90 } ].each do |params|
      api :get, "/scans/#{foreign.id}/image", params: params
      assert_response :not_found
      assert_equal "not_found", error["code"]
    end
  end

  private

  def attach_photo(scan)
    scan.image.attach(io: StringIO.new(self.class.jpeg), filename: "tray.jpg", content_type: "image/jpeg")
  end

  def photo = Vips::Image.new_from_buffer(response.body, "")

  def assert_private_jpeg
    assert_response :success
    assert_equal "image/jpeg", response.media_type
    assert_match(/\Ainline/, response.headers["Content-Disposition"])
    assert_match(/private/, response.headers["Cache-Control"])
  end
end
