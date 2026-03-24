module Vision
  class GlmAdapter < BaseAdapter
    API_URL = "https://open.bigmodel.cn/api/paas/v4/chat/completions"
    MODEL = "glm-4.6v"

    def analyze(base64_image)
      conn = Faraday.new(url: API_URL) do |f|
        f.request :json
        f.response :json
        f.options.timeout = 120
        f.options.open_timeout = 30
      end

      response = conn.post do |req|
        req.headers["Authorization"] = "Bearer #{api_key}"
        req.body = {
          model: MODEL,
          messages: build_messages(base64_image),
          temperature: 0.1,
          max_tokens: 2000
        }
      end

      if response.success?
        content = response.body.dig("choices", 0, "message", "content")
        parse_response(content || "[]")
      else
        Rails.logger.error("GLM API error: #{response.status} #{response.body}")
        []
      end
    end

    private

    def api_key
      ENV.fetch("GLM_API_KEY")
    end
  end
end
