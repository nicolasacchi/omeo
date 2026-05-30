module Telegram
  # OpenAI-compatible chat-completions transport for the AI router. Owns the
  # Faraday connection and all env-driven config, so AiRouter is left with intent
  # routing only. Defaults preserve GLM-4.6 behaviour (unset env keeps routing via
  # the original Zhipu endpoint); override via AI_ROUTER_* env to point at
  # Kimi/Moonshot or any other compatible endpoint.
  class LlmClient
    DEFAULT_API_URL = "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions"
    DEFAULT_MODEL = "glm-4.6"
    DEFAULT_MAX_TOKENS = 2000
    DEFAULT_TEMPERATURE = 0.1
    READ_TIMEOUT = 30
    OPEN_TIMEOUT = 10

    # Returns the raw assistant content String on success, :error on a non-2xx
    # response, or :timeout when the request times out. Never raises.
    def chat(messages)
      response = connection.post do |req|
        req.headers["Authorization"] = "Bearer #{api_key}"
        body = {
          model: model_name,
          messages: messages,
          temperature: temperature,
          max_tokens: max_tokens
        }
        body[:thinking] = { type: "disabled" } if thinking_disabled?
        req.body = body
      end

      unless response.success?
        Rails.logger.error("AiRouter LLM error: #{response.status}")
        return :error
      end

      response.body.dig("choices", 0, "message", "content")
    rescue Faraday::TimeoutError
      :timeout
    end

    private

    def connection
      Faraday.new(url: api_url) do |f|
        f.request :json
        f.response :json
        f.options.timeout = READ_TIMEOUT
        f.options.open_timeout = OPEN_TIMEOUT
      end
    end

    def api_key
      ENV["AI_ROUTER_API_KEY"].presence || ENV.fetch("GLM_API_KEY")
    end

    def api_url
      ENV.fetch("AI_ROUTER_API_URL", DEFAULT_API_URL)
    end

    def model_name
      ENV.fetch("AI_ROUTER_MODEL", DEFAULT_MODEL)
    end

    def max_tokens
      ENV.fetch("AI_ROUTER_MAX_TOKENS", DEFAULT_MAX_TOKENS.to_s).to_i
    end

    def temperature
      ENV.fetch("AI_ROUTER_TEMPERATURE", DEFAULT_TEMPERATURE.to_s).to_f
    end

    def thinking_disabled?
      ENV["AI_ROUTER_THINKING"] == "disabled"
    end
  end
end
