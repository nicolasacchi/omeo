require "test_helper"

class ScanSessionTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    @user = users(:marco)
  end

  test "rejects non-image content type" do
    session = @family.scan_sessions.build(user: @user, source: :web, status: :processing)
    session.image.attach(io: StringIO.new("not-an-image"), filename: "evil.html", content_type: "text/html")
    refute session.valid?
    assert_match(/JPEG|PNG|WEBP|HEIC/, session.errors[:image].join)
  end

  test "rejects oversized image" do
    session = @family.scan_sessions.build(user: @user, source: :web, status: :processing)
    session.image.attach(io: StringIO.new("x" * 50), filename: "big.jpg", content_type: "image/jpeg")

    original = ScanSession::MAX_IMAGE_BYTES
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, 10)
    begin
      refute session.valid?
      assert_match(/smaller than/, session.errors[:image].join)
    ensure
      ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
      ScanSession.const_set(:MAX_IMAGE_BYTES, original)
    end
  end

  test "accepts valid jpeg under size limit" do
    session = @family.scan_sessions.build(user: @user, source: :web, status: :processing)
    session.image.attach(io: StringIO.new("fake-jpeg-bytes"), filename: "tube.jpg", content_type: "image/jpeg")
    assert session.valid?, session.errors.full_messages.join(", ")
  end

  test "has failed status" do
    assert_includes ScanSession.statuses.keys, "failed"
  end
end
