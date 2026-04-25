module Vision
  # Moonshot AI's Kimi K2.6 — native multimodal MoE, OpenAI-compatible.
  # Tuned defaults assume instant (non-thinking) mode for fast tube-OCR.
  class KimiAdapter < OpenaiCompatibleAdapter
    private

    def api_url
      ENV.fetch("KIMI_API_URL", "https://api.moonshot.ai/v1/chat/completions")
    end

    def api_key
      ENV["KIMI_API_KEY"].presence || ENV.fetch("VISION_API_KEY")
    end

    def model_name
      ENV.fetch("KIMI_MODEL", "kimi-k2.6")
    end
  end
end
