require "test_helper"

class Vision::GlmAdapterTest < ActiveSupport::TestCase
  test "parse_response handles valid JSON" do
    adapter = Vision::GlmAdapter.new
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.95}]'
    results = adapter.send(:parse_response, raw)
    assert_equal 1, results.length
    assert_equal "Belladonna", results[0][:remedy_name]
    assert_equal "30", results[0][:potency]
    assert_equal 0.95, results[0][:confidence]
  end

  test "parse_response handles markdown-wrapped JSON" do
    adapter = Vision::GlmAdapter.new
    raw = "```json\n[{\"remedy_name\":\"Arnica\",\"potency\":\"9\",\"scale\":\"CH\",\"brand\":null,\"confidence\":0.8}]\n```"
    results = adapter.send(:parse_response, raw)
    assert_equal 1, results.length
    assert_equal "Arnica Montana", results[0][:remedy_name]  # fuzzy matched from dictionary
  end

  test "parse_response raises TransientError on unparseable non-blank content" do
    # Non-blank content that yields nothing is retryable, not a genuine empty
    # tray (see Vision::TransientError taxonomy + review finding L3).
    adapter = Vision::GlmAdapter.new
    assert_raises(Vision::TransientError) do
      adapter.send(:parse_response, "not json at all")
    end
  end

  test "parse_response returns empty array when the model genuinely returns []" do
    adapter = Vision::GlmAdapter.new
    assert_equal [], adapter.send(:parse_response, "[]")
  end
end
