require "test_helper"
require "ostruct"

module Telegram
  class LlmClientTest < ActiveSupport::TestCase
    setup do
      @env = ENV.to_h.slice("AI_ROUTER_API_KEY", "GLM_API_KEY", "AI_ROUTER_MODEL", "AI_ROUTER_THINKING")
      ENV["GLM_API_KEY"] = "test-key"
    end

    teardown do
      %w[AI_ROUTER_API_KEY GLM_API_KEY AI_ROUTER_MODEL AI_ROUTER_THINKING].each { |k| ENV.delete(k) }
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
  end
end
