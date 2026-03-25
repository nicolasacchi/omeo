module Vision
  class GlmAdapter < BaseAdapter
    API_URL = "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions"

    def analyze(base64_image)
      conn = Faraday.new(url: API_URL) do |f|
        f.request :json
        f.response :json
        f.options.timeout = 180
        f.options.open_timeout = 15
      end

      response = conn.post do |req|
        req.headers["Authorization"] = "Bearer #{api_key}"
        req.body = {
          model: model_name,
          messages: build_messages(base64_image),
          temperature: 0.7,
          max_tokens: 4000
        }
      end

      if response.success?
        message = response.body.dig("choices", 0, "message")
        content = message&.dig("content")

        # GLM-4.6V may return reasoning in reasoning_content and result in content
        if content.blank? && message&.dig("reasoning_content").present?
          Rails.logger.warn("GLM API returned reasoning but empty content")
          content = message["reasoning_content"]
        end

        Rails.logger.info("GLM API response content (first 500 chars): #{content&.first(500)}")
        parse_response(content || "[]")
      else
        Rails.logger.error("GLM API error: #{response.status} #{response.body}")
        []
      end
    rescue Faraday::TimeoutError => e
      Rails.logger.error("GLM API timeout: #{e.message}")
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
