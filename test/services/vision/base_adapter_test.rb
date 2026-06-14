require "test_helper"

class Vision::BaseAdapterTest < ActiveSupport::TestCase
  setup do
    @adapter = Vision::BaseAdapter.new
  end

  # Minimal stand-in for a Faraday response (Struct can't have a `success?`
  # member name), used to exercise handle_vision_response's status branching.
  def fake_response(status, body = {})
    Object.new.tap do |o|
      o.define_singleton_method(:success?) { status.between?(200, 299) }
      o.define_singleton_method(:status) { status }
      o.define_singleton_method(:body) { body }
    end
  end

  test "parse_response accepts canonical scale + potency" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "30", out[0][:potency]
    assert_equal "CH", out[0][:scale]
  end

  test "parse_response rejects items with non-canonical scale (e.g. MK as scale)" do
    raw = '[{"remedy_name":"Nux Vomica","potency":"1MK","scale":"MK","brand":"Boiron","confidence":0.9}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 0, out.length, "row with non-canonical scale should be rejected"
  end

  test "parse_response rejects items with malformed potency" do
    raw = '[{"remedy_name":"Sulphur","potency":"abc","scale":"CH","brand":null,"confidence":0.5}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 0, out.length
  end

  test "parse_response accepts high-potency codes 1M, 10M, MK, XMK, LMK" do
    raw = '[
      {"remedy_name":"Nux Vomica","potency":"1M","scale":"K","brand":"Boiron","confidence":0.9},
      {"remedy_name":"Sulphur","potency":"MK","scale":"K","brand":"Boiron","confidence":0.9},
      {"remedy_name":"Lycopodium","potency":"XMK","scale":"K","brand":"Boiron","confidence":0.9}
    ]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 3, out.length
    assert_equal %w[1M MK XMK], out.map { |i| i[:potency] }
  end

  test "parse_response upcases scale" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"ch","brand":null,"confidence":0.5}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "CH", out[0][:scale]
  end

  test "parse_response salvages a truncated array, recovering the complete objects" do
    # Two complete tubes, then a third object cut off mid-write (no closing brace/bracket).
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9},' \
          '{"remedy_name":"Nux Vomica","potency":"200","scale":"K","brand":"Boiron","confidence":0.8},' \
          '{"remedy_name":"Arnica","potency":"9","sca'
    out = @adapter.send(:parse_response, raw)
    assert_equal 2, out.length, "should recover the two complete tubes from the truncated array"
    assert_equal "Belladonna", out[0][:remedy_name]
    assert_equal "200", out[1][:potency]
  end

  test "parse_response coerces a single tube object into a one-element array" do
    raw = '{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9}'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "CH", out[0][:scale]
  end

  test "parse_response unwraps a {tubes:[...]} wrapper object" do
    raw = '{"tubes":[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9}]}'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
  end

  # A non-2xx response must raise a domain error (not silently return []), so a
  # transient API failure can't masquerade as an empty tray.
  test "handle_vision_response raises TransientError on 429 and 5xx" do
    [ 429, 500, 503 ].each do |status|
      assert_raises(Vision::TransientError, "status #{status} should be retryable") do
        @adapter.send(:handle_vision_response, fake_response(status), "Test")
      end
    end
  end

  test "handle_vision_response raises ApiError on a non-retryable 4xx" do
    [ 400, 401, 403 ].each do |status|
      assert_raises(Vision::ApiError, "status #{status} should be a hard failure") do
        @adapter.send(:handle_vision_response, fake_response(status), "Test")
      end
    end
  end

  test "handle_vision_response parses content on success" do
    body = { "choices" => [ { "message" => { "content" => '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.9}]' } } ] }
    out = @adapter.send(:handle_vision_response, fake_response(200, body), "Test")
    assert_equal 1, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
  end

  test "parse_response logs warnings on rejection" do
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    raw = '[{"remedy_name":"Bad","potency":"1MK","scale":"MK","brand":null,"confidence":0.5}]'
    @adapter.send(:parse_response, raw)
    assert_match(/Vision: rejecting/, io.string)
  ensure
    Rails.logger = original
  end
end
