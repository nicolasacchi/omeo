module Llm
  # Sends one chat-completions request to one provider. Walking the provider
  # chain is the caller's job. Error messages carry status codes only: provider
  # error texts can echo the key or the prompt.
  class Client
    class Error < StandardError; end
    # May succeed on retry: 408, 429, 5xx, connection failure, no usable answer.
    class TransientError < Error; end
    class TimeoutError < TransientError; end
    # Any other non-2xx: bad key, unknown model, malformed request.
    class PermanentError < Error; end

    OPEN_TIMEOUT = 5
    REQUEST_OPTIONS = {
      # Reasoning tokens count towards max_tokens.
      text: { temperature: 0.3, max_tokens: 3000, response_format: { type: "json_object" } },
      # No response_format: the vision answer is a JSON array, not an object.
      vision: { temperature: 0.3, max_tokens: 16_000 }
    }.freeze

    def initialize(provider)
      @provider = provider
    end

    # Returns the assistant's content, always a non-blank String, or raises an
    # Llm::Client::Error.
    def complete(kind:, messages:, read_timeout:)
      model = @provider.model(kind)
      body = { model: model, messages: messages, **REQUEST_OPTIONS.fetch(kind), **@provider.extra_body }
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      response = post(body, read_timeout)
      log_usage(kind, model, response.status, started_at, response.body)
      extract_content(response)
    rescue Faraday::TimeoutError
      log_usage(kind, model, "timeout", started_at)
      raise TimeoutError, "#{@provider.name} timed out"
    rescue Faraday::Error => e
      log_usage(kind, model, "connection_error", started_at)
      raise TransientError, "#{@provider.name} request failed (#{e.class})"
    end

    private

    def post(body, read_timeout)
      connection = Faraday.new(url: @provider.url) do |f|
        f.request :json
        f.response :json, parser_options: AnswerJson::OPTIONS
        f.options.timeout = read_timeout
        f.options.open_timeout = OPEN_TIMEOUT
      end

      # The socket timeout restarts on every byte received, and a provider may
      # pad a slow response with keep-alive whitespace, so cap the whole call.
      # The connection is used once, so interrupting it leaves nothing behind.
      Timeout.timeout(read_timeout, Faraday::TimeoutError) do
        connection.post do |req|
          req.headers["Authorization"] = "Bearer #{@provider.api_key}"
          req.body = body
        end
      end
    end

    def extract_content(response)
      unless response.success?
        error_class = transient_status?(response.status) ? TransientError : PermanentError
        raise error_class, "#{@provider.name} returned HTTP #{response.status}"
      end

      # OpenRouter reports upstream failures inside an HTTP 200.
      body = response.body.is_a?(Hash) ? response.body : {}
      choice = body.dig("choices", 0) || {}
      if (error = body["error"] || choice["error"])
        code = error["code"] if error.is_a?(Hash)
        raise TransientError, "#{@provider.name} returned an error body (code #{code.inspect})"
      end

      content = choice.dig("message", "content")
      return content if content.is_a?(String) && content.present?

      raise TransientError, "#{@provider.name} returned no content"
    end

    def transient_status?(status)
      status == 408 || status == 429 || status >= 500
    end

    def log_usage(kind, model, status, started_at, body = nil)
      usage = body["usage"] if body.is_a?(Hash)
      usage ||= {}
      elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      Rails.logger.info(
        "llm.usage kind=#{kind} provider=#{@provider.name} model=#{model} status=#{status} " \
        "prompt_tokens=#{usage["prompt_tokens"]} completion_tokens=#{usage["completion_tokens"]} " \
        "total_tokens=#{usage["total_tokens"]} elapsed_ms=#{elapsed_ms}"
      )
    end
  end
end
