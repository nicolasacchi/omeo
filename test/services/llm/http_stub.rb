# Replaces Faraday with a queue of canned outcomes, one per request.
module LlmHttpStub
  ENV_KEYS = %w[
    LLM_PROVIDERS OPENROUTER_API_KEY LUMO_API_KEY
    OPENROUTER_TEXT_MODEL OPENROUTER_VISION_MODEL LUMO_TEXT_MODEL LUMO_VISION_MODEL
  ].freeze
  OPENROUTER_KEY = "sk-openrouter-secret"
  LUMO_KEY = "sk-lumo-secret"

  Options = Struct.new(:timeout, :open_timeout)
  Request = Struct.new(:url, :headers, :body, :options)
  Response = Data.define(:status, :body) do
    def success? = status.between?(200, 299)
  end

  class FakeConnection
    attr_reader :options

    def initialize(url, outcomes, requests)
      @url = url
      @outcomes = outcomes
      @requests = requests
      @options = Options.new
    end

    def request(*) = nil
    def response(*) = nil

    def post
      req = Request.new(url: @url, headers: {}, options: @options)
      yield req
      @requests << req
      raise "unexpected extra LLM request to #{@url}" if @outcomes.empty?

      outcome = @outcomes.shift
      outcome = outcome.call if outcome.is_a?(Proc)
      outcome.is_a?(Exception) ? raise(outcome) : outcome
    end
  end

  def self.included(base)
    base.setup do
      @llm_env = ENV.to_h.slice(*ENV_KEYS)
      ENV_KEYS.each { |key| ENV.delete(key) }
      ENV["OPENROUTER_API_KEY"] = OPENROUTER_KEY
      ENV["LUMO_API_KEY"] = LUMO_KEY
    end
    base.teardown do
      ENV_KEYS.each { |key| ENV.delete(key) }
      ENV.update(@llm_env)
    end
  end

  # Yields with the outcomes queued; returns the requests that were sent.
  def with_llm(*outcomes)
    requests = []
    Faraday.singleton_class.alias_method(:_real_new, :new)
    Faraday.singleton_class.define_method(:new) do |url:, &block|
      FakeConnection.new(url, outcomes, requests).tap { |connection| block.call(connection) }
    end
    yield
    requests
  ensure
    Faraday.singleton_class.alias_method(:new, :_real_new)
  end

  def answer(content, usage: nil)
    http(200, { "choices" => [ { "message" => { "content" => content } } ], "usage" => usage }.compact)
  end

  def http(status, body = {})
    Response.new(status: status, body: body)
  end

  def capture_logs
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = original
  end
end
