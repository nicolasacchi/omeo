require "test_helper"
require_relative "../llm/http_stub"

module Telegram
  class LlmClientTest < ActiveSupport::TestCase
    include LlmHttpStub

    # Returns [ chat result, answered_by, requested hosts ].
    def chat(*outcomes)
      client = LlmClient.new
      result = nil
      requests = with_llm(*outcomes) { result = client.chat([]) }
      [ result, client.answered_by, requests.map { |r| URI(r.url).host } ]
    end

    test "returns the primary's answer without calling the fallback" do
      result, answered_by, hosts = chat(answer("hi"))
      assert_equal "hi", result
      assert_equal "openrouter/nvidia/nemotron-3.5-super-vl:free", answered_by
      assert_equal %w[openrouter.ai], hosts
    end

    test "falls back to lumo on any primary failure" do
      [
        http(429), http(401), Faraday::TimeoutError.new("boom"),
        http(200, { "error" => { "code" => 502 } }), answer("")
      ].each do |failure|
        result, answered_by, hosts = chat(failure, answer("from lumo"))
        assert_equal "from lumo", result
        assert_equal "lumo/lumo-max", answered_by
        assert_equal %w[openrouter.ai lumo-api.proton.me], hosts
      end
    end

    test "when everyone fails the last failure decides between :timeout and :error" do
      timeout = Faraday::TimeoutError.new("boom")
      assert_equal [ :timeout, nil ], chat(http(500), timeout).first(2)
      assert_equal [ :error, nil ], chat(timeout, http(500)).first(2)
    end

    test "skips a provider without a key" do
      ENV.delete("OPENROUTER_API_KEY")
      assert_equal %w[lumo-api.proton.me], chat(answer("hi")).last
    end

    test "returns :error and logs when no provider is configured" do
      ENV.delete("OPENROUTER_API_KEY")
      ENV.delete("LUMO_API_KEY")
      logs = capture_logs { assert_equal :error, chat.first }
      assert_match(/no LLM provider configured/, logs)
    end

    test "returns :error and logs the name of an unknown provider" do
      ENV["LLM_PROVIDERS"] = "acme"
      logs = capture_logs { assert_equal :error, chat.first }
      assert_match(/acme/, logs)
    end

    test "gives each provider 12 seconds" do
      requests = with_llm(http(503), answer("hi")) { LlmClient.new.chat([]) }
      assert_equal [ 12, 12 ], requests.map { |r| r.options.timeout }
    end
  end
end
