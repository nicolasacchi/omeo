require "test_helper"
require "ostruct"

class Vision::KimiAdapterTest < ActiveSupport::TestCase
  setup do
    @env_backup = ENV.to_h.slice("VISION_PROVIDER", "VISION_API_KEY", "KIMI_API_KEY", "KIMI_MODEL", "KIMI_API_URL", "VISION_THINKING", "VISION_MAX_TOKENS", "VISION_TEMPERATURE")
    ENV["KIMI_API_KEY"] = "test-kimi-key"
  end

  teardown do
    %w[VISION_PROVIDER VISION_API_KEY KIMI_API_KEY KIMI_MODEL KIMI_API_URL VISION_THINKING VISION_MAX_TOKENS VISION_TEMPERATURE].each { |k| ENV.delete(k) }
    @env_backup.each { |k, v| ENV[k] = v }
  end

  test "factory selects KimiAdapter when VISION_PROVIDER=kimi" do
    ENV["VISION_PROVIDER"] = "kimi"
    assert_instance_of Vision::KimiAdapter, Vision::Adapter.instance
  end

  test "default model is kimi-k2.6" do
    assert_equal "kimi-k2.6", Vision::KimiAdapter.new.send(:model_name)
  end

  test "default api url is moonshot v1 chat completions" do
    assert_equal "https://api.moonshot.ai/v1/chat/completions", Vision::KimiAdapter.new.send(:api_url)
  end

  test "prompt appends canonical-scale parsing rules and examples" do
    p = Vision::KimiAdapter.new.send(:prompt)
    assert_includes p, "FIELD PARSING RULES"
    assert_includes p, "scale` MUST be one of these canonical letters"
    assert_includes p, "CH, K, LM, DH, D, X"
    assert_includes p, "Nux Vomica 1M K"
    assert_includes p, %("potency":"1M",  "scale":"K")
    # Base prompt still present
    assert_includes p, "remedy_name"
  end

  test "request body includes thinking disabled by default (Kimi instant mode is mandatory)" do
    # VISION_THINKING unset → instant mode must still be the default, otherwise
    # Kimi burns its token budget on reasoning_content and returns no JSON.
    captured = capture_request { |adapter| adapter.analyze("BASE64IMG") }
    assert_equal "disabled", captured.dig(:thinking, :type)
  end

  test "request body includes thinking disabled when VISION_THINKING=disabled" do
    ENV["VISION_THINKING"] = "disabled"
    captured = capture_request { |adapter| adapter.analyze("BASE64IMG") }
    assert_equal "disabled", captured.dig(:thinking, :type)
  end

  test "request body omits thinking only with explicit VISION_THINKING=enabled opt-in" do
    ENV["VISION_THINKING"] = "enabled"
    captured = capture_request { |adapter| adapter.analyze("BASE64IMG") }
    refute captured.key?(:thinking)
  end

  test "request body uses kimi-k2.6 model" do
    captured = capture_request { |adapter| adapter.analyze("BASE64IMG") }
    assert_equal "kimi-k2.6", captured[:model]
  end

  test "request body honours VISION_MAX_TOKENS env override" do
    ENV["VISION_MAX_TOKENS"] = "8000"
    captured = capture_request { |adapter| adapter.analyze("BASE64IMG") }
    assert_equal 8000, captured[:max_tokens]
  end

  private

  def capture_request
    captured_body = nil
    fake_response = OpenStruct.new(
      success?: true,
      body: { "choices" => [ { "message" => { "content" => "[]" } } ] }
    )

    fake_conn = Object.new
    fake_conn.define_singleton_method(:post) do |&block|
      req = OpenStruct.new(headers: {}, body: nil)
      block.call(req)
      captured_body = req.body
      fake_response
    end

    Faraday.singleton_class.alias_method :_real_new, :new
    Faraday.singleton_class.define_method(:new) { |*_args, **_kwargs, &_blk| fake_conn }
    begin
      yield Vision::KimiAdapter.new
    ensure
      Faraday.singleton_class.alias_method :new, :_real_new
    end

    captured_body
  end
end
