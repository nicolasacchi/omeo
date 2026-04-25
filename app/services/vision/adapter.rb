module Vision
  class Adapter
    def self.instance
      case ENV.fetch("VISION_PROVIDER", "glm")
      when "glm"               then GlmAdapter.new
      when "kimi"              then KimiAdapter.new
      when "openai_compatible" then OpenaiCompatibleAdapter.new
      else                          GlmAdapter.new
      end
    end
  end
end
