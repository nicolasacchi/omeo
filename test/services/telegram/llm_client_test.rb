require "test_helper"
require "ostruct"

module Telegram
  class LlmClientTest < ActiveSupport::TestCase
    setup do
      @env = ENV.to_h.slice("AI_ROUTER_API_KEY", "GLM_API_KEY", "AI_ROUTER_MODEL", "AI_ROUTER_THINKING", "AI_ROUTER_API_URL")
      ENV["GLM_API_KEY"] = "test-key"
    end

    teardown do
      %w[AI_ROUTER_API_KEY GLM_API_KEY AI_ROUTER_MODEL AI_ROUTER_THINKING AI_ROUTER_API_URL].each { |k| ENV.delete(k) }
      @env.each { |k, v| ENV[k] = v }
    end

    def with_response(resp)
      conn = Object.new
      conn.define_singleton_method(:post) do |&blk|
        blk.call(OpenStruct.new(headers: {}, body: nil))
        resp.is_a?(Exception) ? raise(resp) : resp
      end
      Faraday.singleton_class.alias_method(:_real_new, :new)
      Faraday.singleton_class.define_method(:new) { |*_a, **_k, &_b| conn }
      yield
    ensure
      Faraday.singleton_class.alias_method(:new, :_real_new)
    end

    # Like with_response, but also captures the request body the caller built
    # (headers/body mutated on the yielded OpenStruct), so tests can assert on
    # what was actually sent (e.g. the `thinking` flag).
    def capture_request_body(resp)
      captured = nil
      conn = Object.new
      conn.define_singleton_method(:post) do |&blk|
        req = OpenStruct.new(headers: {}, body: nil)
        blk.call(req)
        captured = req.body
        resp
      end
      Faraday.singleton_class.alias_method(:_real_new, :new)
      Faraday.singleton_class.define_method(:new) { |*_a, **_k, &_b| conn }
      yield
      captured
    ensure
      Faraday.singleton_class.alias_method(:new, :_real_new)
    end

    def ok_response(extra_body = {})
      OpenStruct.new(success?: true, body: { "choices" => [ { "message" => { "content" => "hi" } } ] }.merge(extra_body))
    end

    test "returns the assistant content string on success" do
      ok = OpenStruct.new(success?: true, body: { "choices" => [ { "message" => { "content" => "hi" } } ] })
      with_response(ok) { assert_equal "hi", LlmClient.new.chat([]) }
    end

    test "returns :error on a non-success response" do
      bad = OpenStruct.new(success?: false, status: 500, body: {})
      with_response(bad) { assert_equal :error, LlmClient.new.chat([]) }
    end

    test "returns :timeout when the request times out" do
      with_response(Faraday::TimeoutError.new("boom")) { assert_equal :timeout, LlmClient.new.chat([]) }
    end

    test "defaults to the GLM model when AI_ROUTER_MODEL is unset" do
      assert_equal "glm-4.6", LlmClient::DEFAULT_MODEL
    end

    # --- L4: thinking polarity depends on the endpoint ---

    test "defaults thinking DISABLED for a moonshot api_url with no override" do
      ENV["AI_ROUTER_API_URL"] = "https://api.moonshot.ai/v1/chat/completions"
      body = capture_request_body(ok_response) { LlmClient.new.chat([]) }
      assert_equal "disabled", body.dig(:thinking, :type)
    end

    test "moonshot api_url honors AI_ROUTER_THINKING=enabled to opt back into thinking" do
      ENV["AI_ROUTER_API_URL"] = "https://api.moonshot.ai/v1/chat/completions"
      ENV["AI_ROUTER_THINKING"] = "enabled"
      body = capture_request_body(ok_response) { LlmClient.new.chat([]) }
      refute body.key?(:thinking)
    end

    test "GLM (default) api_url leaves thinking enabled unless explicitly disabled" do
      body = capture_request_body(ok_response) { LlmClient.new.chat([]) }
      refute body.key?(:thinking)
    end

    test "GLM api_url still supports AI_ROUTER_THINKING=disabled" do
      ENV["AI_ROUTER_THINKING"] = "disabled"
      body = capture_request_body(ok_response) { LlmClient.new.chat([]) }
      assert_equal "disabled", body.dig(:thinking, :type)
    end

    # --- L7: usage/elapsed_ms observability ---

    test "logs usage tokens and elapsed_ms on a successful call" do
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      resp = ok_response("usage" => { "prompt_tokens" => 12, "completion_tokens" => 5, "total_tokens" => 17 })
      with_response(resp) { LlmClient.new.chat([]) }
      assert_match(/ai_router\.llm\.usage model=glm-4\.6 prompt_tokens=12 completion_tokens=5 total_tokens=17 elapsed_ms=\d+/, io.string)
    ensure
      Rails.logger = original
    end

    test "logs elapsed_ms with timeout=true on a timeout" do
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      with_response(Faraday::TimeoutError.new("boom")) { LlmClient.new.chat([]) }
      assert_match(/ai_router\.llm\.usage model=glm-4\.6 elapsed_ms=\d+ timeout=true/, io.string)
    ensure
      Rails.logger = original
    end
  end
end
