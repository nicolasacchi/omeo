require "test_helper"
require_relative "http_stub"

class Llm::ClientTest < ActiveSupport::TestCase
  include LlmHttpStub

  MESSAGES = [ { role: "user", content: "private prompt" } ].freeze

  def complete(provider: "openrouter", kind: :text, read_timeout: 12)
    Llm::Client.new(Llm::Provider.find(provider)).complete(kind: kind, messages: MESSAGES, read_timeout: read_timeout)
  end

  def failure_for(outcome)
    error = nil
    with_llm(outcome) { error = assert_raises(Llm::Client::Error) { complete } }
    error
  end

  test "sends an authenticated text request in JSON mode with low reasoning effort" do
    content = nil
    request = with_llm(answer("hi")) { content = complete }.sole

    assert_equal "hi", content
    assert_equal "https://openrouter.ai/api/v1/chat/completions", request.url
    assert_equal "Bearer #{OPENROUTER_KEY}", request.headers["Authorization"]
    assert_equal 12, request.options.timeout
    assert_equal 5, request.options.open_timeout
    assert_equal(
      {
        model: "nvidia/nemotron-3.5-super-vl:free", messages: MESSAGES, temperature: 0.3, max_tokens: 3000,
        response_format: { type: "json_object" }, reasoning: { effort: "low" }
      },
      request.body
    )
  end

  test "a vision request to lumo has no response_format and no extra body" do
    request = with_llm(answer("[]")) { complete(provider: "lumo", kind: :vision) }.sole

    assert_equal "https://lumo-api.proton.me/v1/chat/completions", request.url
    assert_equal({ model: "lumo-max", messages: MESSAGES, temperature: 0.3, max_tokens: 16_000 }, request.body)
  end

  test "408, 429 and 5xx are transient" do
    [ 408, 429, 500, 503 ].each do |status|
      assert_instance_of Llm::Client::TransientError, failure_for(http(status)), "HTTP #{status}"
    end
  end

  test "other 4xx are permanent" do
    [ 400, 401, 402, 404 ].each do |status|
      assert_instance_of Llm::Client::PermanentError, failure_for(http(status)), "HTTP #{status}"
    end
  end

  test "timeouts and connection failures are transient, and timeouts are recognisable" do
    assert_instance_of Llm::Client::TimeoutError, failure_for(Faraday::TimeoutError.new("boom"))
    assert_instance_of Llm::Client::TransientError, failure_for(Faraday::ConnectionFailed.new("refused"))
    assert_instance_of Llm::Client::TransientError, failure_for(Faraday::ParsingError.new("bad json"))
  end

  test "a response that keeps trickling past the read timeout is a timeout" do
    with_llm(-> { sleep 5 }) do
      assert_raises(Llm::Client::TimeoutError) { complete(read_timeout: 0.05) }
    end
  end

  test "HTTP 200 without a usable answer is a transient failure" do
    {
      "top-level error" => { "error" => { "code" => 429, "message" => "busy" } },
      "string error" => { "error" => "busy" },
      "choice error" => { "choices" => [ { "error" => { "code" => 502 }, "message" => { "content" => "partial" } } ] },
      "blank content" => { "choices" => [ { "message" => { "content" => " \n" } } ] },
      "null content" => { "choices" => [ { "message" => { "content" => nil } } ] },
      "no choices" => { "choices" => [] },
      "not JSON" => "<html></html>"
    }.each do |label, body|
      assert_instance_of Llm::Client::TransientError, failure_for(http(200, body)), label
    end
  end

  test "logs one usage line per call" do
    usage = { "prompt_tokens" => 12, "completion_tokens" => 5, "total_tokens" => 17 }
    logs = capture_logs { with_llm(answer("hi", usage: usage)) { complete } }

    assert_equal 1, logs.lines.size
    assert_match(
      /llm\.usage kind=text provider=openrouter model=nvidia\S+ status=200 prompt_tokens=12 completion_tokens=5 total_tokens=17 elapsed_ms=\d+/,
      logs
    )
  end

  test "logs a timed out call" do
    logs = capture_logs { failure_for(Faraday::TimeoutError.new("boom")) }
    assert_match(/llm\.usage kind=text provider=openrouter .*status=timeout .*elapsed_ms=\d+/, logs)
  end

  test "neither logs nor errors contain the key or the prompt, even when the provider echoes them" do
    echo = { "error" => { "code" => 401, "message" => "bad key #{OPENROUTER_KEY} for private prompt" } }
    [ http(200, echo), http(401, echo) ].each do |response|
      error = nil
      logs = capture_logs { error = failure_for(response) }
      assert_no_match(/#{OPENROUTER_KEY}|private prompt/, logs + error.message)
    end
  end
end
