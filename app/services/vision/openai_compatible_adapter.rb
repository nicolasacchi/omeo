module Vision
  class OpenaiCompatibleAdapter < BaseAdapter
    DEFAULT_READ_TIMEOUT = 120
    DEFAULT_OPEN_TIMEOUT = 30
    DEFAULT_MAX_TOKENS = 4000
    DEFAULT_TEMPERATURE = 0.3
    MAX_LOGGED_CONTENT = 200

    def analyze(base64_image)
      conn = Faraday.new(url: api_url) do |f|
        f.request :json
        f.response :json
        f.options.timeout = read_timeout
        f.options.open_timeout = open_timeout
      end

      response = conn.post do |req|
        req.headers["Authorization"] = "Bearer #{api_key}"
        body = {
          model: model_name,
          messages: build_messages(base64_image),
          temperature: temperature,
          max_tokens: max_tokens
        }
        # Moonshot's REST API expects `thinking` at top level (the `extra_body`
        # convention is a Python-SDK construct). Kimi K2.6 also constrains
        # temperature: 1.0 with thinking enabled, 0.6 with thinking disabled —
        # we set 0.6 in env to match the disabled mode used here.
        body[:thinking] = { type: "disabled" } if thinking_disabled?
        req.body = body
      end

      if response.success?
        content = response.body.dig("choices", 0, "message", "content")
        Rails.logger.info("Vision API (#{provider_label}) returned #{content.to_s.bytesize} bytes (first #{MAX_LOGGED_CONTENT}): #{content&.first(MAX_LOGGED_CONTENT)&.gsub(/[[:cntrl:]]/, ' ')}")
        parse_response(content || "[]")
      else
        Rails.logger.error("Vision API error (#{provider_label}): #{response.status} #{response.body.to_s.first(500)}")
        []
      end
    rescue Faraday::TimeoutError, Timeout::Error => e
      Rails.logger.error("Vision API timeout (#{provider_label}): #{e.class} #{e.message}")
      []
    rescue Faraday::ConnectionFailed => e
      Rails.logger.error("Vision API connection failed (#{provider_label}): #{e.message}")
      []
    end

    private

    def api_url
      ENV.fetch("VISION_API_URL", "https://api.deepseek.com/chat/completions")
    end

    def api_key
      ENV.fetch("VISION_API_KEY")
    end

    def model_name
      ENV.fetch("VISION_MODEL", "deepseek-chat")
    end

    def read_timeout
      ENV.fetch("VISION_READ_TIMEOUT", DEFAULT_READ_TIMEOUT.to_s).to_i
    end

    def open_timeout
      ENV.fetch("VISION_OPEN_TIMEOUT", DEFAULT_OPEN_TIMEOUT.to_s).to_i
    end

    def max_tokens
      ENV.fetch("VISION_MAX_TOKENS", DEFAULT_MAX_TOKENS.to_s).to_i
    end

    def temperature
      ENV.fetch("VISION_TEMPERATURE", DEFAULT_TEMPERATURE.to_s).to_f
    end

    def thinking_disabled?
      ENV["VISION_THINKING"] == "disabled"
    end

    def provider_label
      self.class.name.split("::").last
    end
  end
end
