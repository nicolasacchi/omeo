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

      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      response = conn.post do |req|
        req.headers["Authorization"] = "Bearer #{api_key}"
        req.body = {
          model: model_name,
          messages: build_messages(base64_image),
          temperature: 0.1,
          max_tokens: 16000
        }
      end

      handle_vision_response(response, "GLM", max_logged: MAX_LOGGED_CONTENT, started_at: started_at)
    rescue Faraday::TimeoutError, Timeout::Error => e
      Rails.logger.error("GLM API timeout: #{e.class} #{e.message}")
      raise Vision::TransientError, "GLM timeout: #{e.message}"
    rescue Faraday::ConnectionFailed => e
      Rails.logger.error("GLM API connection failed: #{e.message}")
      raise Vision::TransientError, "GLM connection failed: #{e.message}"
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
