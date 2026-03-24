module Vision
  class BaseAdapter
    PROMPT = <<~PROMPT
      Analyze this photo of homeopathic remedy tubes. For each visible tube, extract:
      - remedy_name: the Latin name of the remedy (e.g. "Belladonna", "Arnica Montana", "Nux Vomica")
      - potency: the number or code (e.g. "30", "200", "MK", "LMK", "XMK", "1000")
      - scale: the dilution scale (e.g. "CH", "LM", "K")
      - brand: the manufacturer if visible (e.g. "Boiron", "Cemon Dynamis", "UNDA")
      - confidence: your confidence in the reading from 0.0 to 1.0

      Return ONLY valid JSON, no markdown, no preamble. Format:
      [{"remedy_name":"...","potency":"...","scale":"...","brand":"...","confidence":0.0}]

      If a field is not legible, use null for that field and lower the confidence.
    PROMPT

    def analyze(base64_image)
      raise NotImplementedError
    end

    private

    def parse_response(raw_text)
      cleaned = raw_text.strip
      cleaned = cleaned.gsub(/\A```(?:json)?\s*/, "").gsub(/\s*```\z/, "")
      JSON.parse(cleaned).map do |item|
        {
          remedy_name: item["remedy_name"],
          potency: item["potency"],
          scale: item["scale"],
          brand: item["brand"],
          confidence: (item["confidence"] || 0.5).to_f
        }
      end
    rescue JSON::ParserError => e
      Rails.logger.error("Vision API response parse error: #{e.message}\nRaw: #{raw_text}")
      []
    end

    def build_messages(base64_image)
      mime_type = base64_image.start_with?("/9j") ? "image/jpeg" : "image/png"
      [
        {
          role: "user",
          content: [
            { type: "text", text: PROMPT },
            { type: "image_url", image_url: { url: "data:#{mime_type};base64,#{base64_image}" } }
          ]
        }
      ]
    end
  end
end
