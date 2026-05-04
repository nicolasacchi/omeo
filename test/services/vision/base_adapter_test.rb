require "test_helper"

class Vision::BaseAdapterTest < ActiveSupport::TestCase
  setup do
    @adapter = Vision::BaseAdapter.new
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
