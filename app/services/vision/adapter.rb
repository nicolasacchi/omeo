module Vision
  class Adapter
    def self.instance
      case ENV.fetch("VISION_PROVIDER", "glm")
      when "glm"
        GlmAdapter.new
      when "openai_compatible"
        OpenaiCompatibleAdapter.new
      else
        GlmAdapter.new
      end
    end
  end
end
