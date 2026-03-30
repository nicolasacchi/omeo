module Vision
  class GlmAdapter < BaseAdapter
    API_URL = "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions"

    TOTAL_TIMEOUT = 600 # seconds — reasoning model needs 3-8 min for complex images

    def analyze(base64_image)
      conn = Faraday.new(url: API_URL) do |f|
        f.request :json
        f.response :json
        f.options.timeout = TOTAL_TIMEOUT
        f.options.open_timeout = 15
      end

      response = Timeout.timeout(TOTAL_TIMEOUT) do
        conn.post do |req|
          req.headers["Authorization"] = "Bearer #{api_key}"
          req.body = {
            model: model_name,
            messages: build_messages(base64_image),
            temperature: 0.1,
            max_tokens: 16000
          }
        end
      end

      if response.success?
        message = response.body.dig("choices", 0, "message")
        content = message&.dig("content")

        Rails.logger.info("GLM API response content (first 500 chars): #{content&.first(500)}")
        parse_response(content || "[]")
      else
        Rails.logger.error("GLM API error: #{response.status} #{response.body}")
        []
      end
    rescue Faraday::TimeoutError, Timeout::Error => e
      Rails.logger.error("GLM API timeout: #{e.class} #{e.message}")
      []
    rescue Faraday::ConnectionFailed => e
      Rails.logger.error("GLM API connection failed: #{e.message}")
      []
    end

    private

    def api_key
      ENV.fetch("GLM_API_KEY")
    end

    def model_name
      ENV.fetch("GLM_MODEL", "glm-4.6v")
    end
  end
end
