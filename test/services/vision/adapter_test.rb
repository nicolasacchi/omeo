require "test_helper"
require_relative "../llm/http_stub"

class Vision::AdapterTest < ActiveSupport::TestCase
  include LlmHttpStub

  JPEG = "/9jBASE64IMAGE"
  TUBES = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9}]'

  setup { @adapter = Vision::Adapter.instance }

  test "returns the primary's tubes without calling the fallback" do
    items = nil
    requests = with_llm(answer(TUBES)) { items = @adapter.analyze(JPEG) }

    assert_equal [ "Belladonna" ], items.pluck(:remedy_name)
    assert_equal "openrouter/nvidia/nemotron-3.5-super-vl:free", @adapter.answered_by
    request = requests.sole
    assert_equal 90, request.options.timeout
    assert_equal "data:image/jpeg;base64,#{JPEG}", request.body.dig(:messages, 0, :content, 1, :image_url, :url)
  end

  test "an empty array is a real answer and does not fail over" do
    items = nil
    requests = with_llm(answer("[]")) { items = @adapter.analyze(JPEG) }
    assert_equal [], items
    assert_equal 1, requests.size
  end

  test "fails over on HTTP failures, error bodies, timeouts and unparseable content" do
    [
      http(429), http(401), http(200, { "error" => { "code" => 502 } }),
      Faraday::TimeoutError.new("boom"), answer("I cannot read this"), answer("```json\n```")
    ].each do |failure|
      items = nil
      with_llm(failure, answer(TUBES)) { items = @adapter.analyze(JPEG) }
      assert_equal [ "Belladonna" ], items.pluck(:remedy_name)
      assert_equal "lumo/lumo-max", @adapter.answered_by
    end
  end

  test "raises TransientError when any failure was transient" do
    [
      [ http(429), http(401) ],
      [ http(401), Faraday::TimeoutError.new("boom") ],
      [ answer("not json"), http(400) ]
    ].each do |failures|
      with_llm(*failures) { assert_raises(Vision::TransientError) { @adapter.analyze(JPEG) } }
    end
  end

  test "raises ApiError when every failure was permanent" do
    with_llm(http(401), http(404)) { assert_raises(Vision::ApiError) { @adapter.analyze(JPEG) } }
  end

  test "raises ApiError when no provider is configured" do
    ENV.delete("OPENROUTER_API_KEY")
    ENV.delete("LUMO_API_KEY")
    with_llm { assert_raises(Vision::ApiError) { @adapter.analyze(JPEG) } }
  end

  test "raises ApiError naming an unknown provider" do
    ENV["LLM_PROVIDERS"] = "acme"
    error = with_llm_error { @adapter.analyze(JPEG) }
    assert_match(/acme/, error.message)
  end

  test "logs contain neither keys nor image data" do
    logs = capture_logs { with_llm(http(429), answer(TUBES)) { @adapter.analyze(JPEG) } }
    assert_match(/llm\.usage kind=vision provider=lumo/, logs)
    assert_no_match(/#{OPENROUTER_KEY}|#{LUMO_KEY}|#{JPEG}/, logs)
  end

  private

  def with_llm_error(&block)
    error = nil
    with_llm { error = assert_raises(Vision::ApiError, &block) }
    error
  end
end
