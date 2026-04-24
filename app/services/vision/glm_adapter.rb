module Vision
  class GlmAdapter < BaseAdapter
    API_URL = "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions"

    # The GLM-4.6V reasoning model needs 3-8 min for complex images. Faraday's
    # read_timeout is authoritative — the previous outer Timeout.timeout wrapper
    # could interrupt non-reentrant code and leak connections.
    READ_TIMEOUT = 600
    OPEN_TIMEOUT = 15
    MAX_LOGGED_CONTENT = 200

    def analyze(base64_image)
      conn = Faraday.new(url: API_URL) do |f|
        f.request :json
        f.response :json
        f.options.timeout = READ_TIMEOUT
        f.options.open_timeout = OPEN_TIMEOUT
      end

      response = conn.post do |req|
        req.headers["Authorization"] = "Bearer #{api_key}"
        req.body = {
          model: model_name,
          messages: build_messages(base64_image),
          temperature: 0.1,
          max_tokens: 16000
        }
      end

      if response.success?
        content = response.body.dig("choices", 0, "message", "content")
        Rails.logger.info("GLM API returned #{content.to_s.bytesize} bytes (first #{MAX_LOGGED_CONTENT} chars): #{content&.first(MAX_LOGGED_CONTENT)&.gsub(/[[:cntrl:]]/, ' ')}")
        parse_response(content || "[]")
      else
        Rails.logger.error("GLM API error: #{response.status}")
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
