module Vision
  class OpenaiCompatibleAdapter < BaseAdapter
    def analyze(base64_image)
      conn = Faraday.new(url: api_url) do |f|
        f.request :json
        f.response :json
        f.options.timeout = 120
        f.options.open_timeout = 30
      end

      response = conn.post do |req|
        req.headers["Authorization"] = "Bearer #{api_key}"
        req.body = {
          model: model_name,
          messages: build_messages(base64_image),
          temperature: 0.1,
          max_tokens: 2000
        }
      end

      if response.success?
        content = response.body.dig("choices", 0, "message", "content")
        parse_response(content || "[]")
      else
        Rails.logger.error("Vision API error: #{response.status} #{response.body}")
        []
      end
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
  end
end
