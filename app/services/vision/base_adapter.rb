module Vision
  class BaseAdapter
    PROMPT = <<~PROMPT
      Analyze this photo of homeopathic remedy tubes/vials. Extract information for EVERY visible tube, even partially visible ones.

      For each tube, extract:
      - remedy_name: the Latin remedy name printed on the label (e.g. "Belladonna", "Arnica Montana", "Nux Vomica", "Kalium Bichromicum")
      - potency: the number/code on the label (e.g. "5", "9", "15", "30", "200", "1000", "MK", "XMK", "LMK")
      - scale: the dilution scale, usually printed right after the potency number (e.g. "CH", "K", "LM", "DH")
      - brand: the manufacturer. Identify by visual cues:
        * Boiron: blue or green cap, white tube with blue/green text, "BOIRON" printed
        * UNDA: orange/brown label, "UNDA" printed, often shorter tubes
        * Cemon Dynamis: yellow label or white tube, "CEMON" or "DYNAMIS" text
        * Lehning: green packaging, "LEHNING" text
        * DHU: "DHU" printed, German manufacturer
        * Weleda: "WELEDA" text, earth-tone packaging
      - tube_type: "granules" (standard tubes) or "globuli" (smaller, rounder pellets, often in dose tubes)
      - confidence: your confidence 0.0 to 1.0. Lower if text is blurry, obscured, or angled.

      IMPORTANT:
      - Count and extract ALL tubes visible, including stacked or overlapping ones
      - Look for text on the FRONT LABEL (remedy name), NEAR THE CAP or bottom (potency+scale), and SIDES (brand)
      - The potency and scale are often written together like "30CH" or "200K" - split them into separate fields
      - Do NOT skip tubes that are partially obscured - include them with lower confidence
      - If you cannot read a field, use null

      Return ONLY valid JSON array, no markdown, no explanation. Format:
      [{"remedy_name":"...","potency":"...","scale":"...","brand":"...","tube_type":"granules","confidence":0.0}]
    PROMPT

    def analyze(base64_image)
      raise NotImplementedError
    end

    private

    def parse_response(raw_text)
      cleaned = raw_text.strip
      cleaned = cleaned.gsub(/\A```(?:json)?\s*/, "").gsub(/\s*```\z/, "")

      items = begin
        JSON.parse(cleaned)
      rescue JSON::ParserError
        # Try to salvage truncated JSON by closing it
        salvage_truncated_json(cleaned)
      end

      return [] unless items.is_a?(Array)

      items.filter_map do |item|
        next unless item.is_a?(Hash) && item["remedy_name"].present?

        remedy_name = item["remedy_name"]
        matched = RemedyDictionary.find_match(remedy_name)
        remedy_name = matched if matched

        {
          remedy_name: remedy_name,
          potency: item["potency"],
          scale: item["scale"],
          brand: item["brand"],
          tube_type: item["tube_type"] || "granules",
          confidence: (item["confidence"] || 0.5).to_f
        }
      end
    rescue => e
      Rails.logger.error("Vision API response parse error: #{e.class} #{e.message}\nRaw: #{raw_text&.first(500)}")
      []
    end

    def salvage_truncated_json(text)
      # Find the last complete JSON object in a truncated array
      # Look for "}," or "}" patterns to find where complete items end
      last_complete = text.rindex("},")
      if last_complete
        truncated = text[0..last_complete] + "}]"
        Rails.logger.warn("Salvaging truncated JSON: cut at position #{last_complete}, attempting parse")
        JSON.parse(truncated)
      else
        Rails.logger.error("Cannot salvage truncated JSON")
        []
      end
    rescue JSON::ParserError => e
      Rails.logger.error("Salvage parse also failed: #{e.message}")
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
