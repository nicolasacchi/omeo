module Vision
  class BaseAdapter
    CANONICAL_SCALES = %w[CH K LM DH D X].freeze
    POTENCY_PATTERN = /\A(?:\d{1,4}|MK|XMK|LMK|1M|10M|CM|MM)\z/.freeze
    PROMPT = <<~PROMPT
      You are an expert homeopathic remedy label reader. Your task is to identify and extract data from EVERY visible tube in this photo.

      ## APPROACH
      First, scan the entire image to count all tubes. Then extract details for each one systematically, left to right, top to bottom. Do not skip any tube, even partially visible ones.

      ## FIELDS TO EXTRACT
      For each tube, extract these fields:
      - remedy_name: the Latin name on the label (e.g. "Belladonna", "Arnica Montana", "Nux Vomica")
      - potency: the number/code (e.g. "5", "9", "30", "200", "MK", "XMK"). Split from scale.
      - scale: the dilution scale after the potency number (e.g. "CH", "K", "LM", "DH")
      - brand: the manufacturer (see visual cues below)
      - tube_type: "granules" (standard tubes) or "globuli" (smaller dose tubes)
      - confidence: a number from 0.0 to 1.0 (NOT a string). Lower if blurry or angled.

      ## BRAND VISUAL CUES
      - Boiron: blue/green cap, white tube, "BOIRON" text
      - UNDA: orange/brown label, "UNDA" text, shorter tubes
      - Cemon Dynamis: yellow label or "CEMON"/"DYNAMIS" text
      - Lehning: green packaging, "LEHNING" text
      - DHU: "DHU" text, German manufacturer
      - Weleda: "WELEDA" text, earth-tone packaging

      ## EXTRACTION RULES
      - Extract ALL tubes, including stacked or overlapping ones
      - Read FRONT LABEL for remedy name, CAP/BOTTOM area for potency+scale, SIDES for brand
      - Potency and scale are often printed together ("30CH", "200K") — split them into separate fields
      - If a field is unreadable, use null
      - Include partially obscured tubes with lower confidence

      ## OUTPUT FORMAT
      Return ONLY a valid JSON array. No markdown, no explanation, no preamble.

      Example output for 3 tubes:
      [{"remedy_name":"Arnica Montana","potency":"30","scale":"CH","brand":"Boiron","tube_type":"granules","confidence":0.9},{"remedy_name":"Nux Vomica","potency":"200","scale":"K","brand":"Cemon Dynamis","tube_type":"granules","confidence":0.8},{"remedy_name":"Belladonna","potency":"5","scale":"CH","brand":"Boiron","tube_type":"globuli","confidence":0.7}]
    PROMPT

    def analyze(base64_image)
      raise NotImplementedError
    end

    private

    # Shared success/error handling for all HTTP adapters. On a 2xx, parse the
    # content (an empty array means the model genuinely found nothing). On a
    # non-2xx, raise a domain error so the job can retry (429/5xx) or fail
    # cleanly (other 4xx) — never silently return [] and look like an empty tray.
    def handle_vision_response(response, provider_label, max_logged: 200)
      if response.success?
        content = response.body.dig("choices", 0, "message", "content")
        Rails.logger.info("Vision API (#{provider_label}) returned #{content.to_s.bytesize} bytes (first #{max_logged}): #{content&.first(max_logged)&.gsub(/[[:cntrl:]]/, ' ')}")
        parse_response(content || "[]")
      else
        Rails.logger.error("Vision API error (#{provider_label}): #{response.status} #{response.body.to_s.first(500)}")
        case response.status
        when 429, 500..599
          raise Vision::TransientError, "#{provider_label} returned #{response.status}"
        else
          raise Vision::ApiError, "#{provider_label} returned #{response.status}"
        end
      end
    end

    def parse_response(raw_text)
      cleaned = raw_text.strip
      cleaned = cleaned.gsub(/\A```(?:json)?\s*/, "").gsub(/\s*```\z/, "")

      items = begin
        JSON.parse(cleaned)
      rescue JSON::ParserError
        # Try to salvage truncated JSON by closing it
        salvage_truncated_json(cleaned)
      end

      items = coerce_to_array(items)
      return [] unless items.is_a?(Array)

      items.filter_map do |item|
        next unless item.is_a?(Hash) && item["remedy_name"].present?

        remedy_name = item["remedy_name"]

        raw_scale = item["scale"].to_s.upcase.strip
        unless CANONICAL_SCALES.include?(raw_scale)
          Rails.logger.warn("Vision: rejecting #{remedy_name.inspect} non-canonical scale=#{raw_scale.inspect} potency=#{item["potency"].inspect}")
          next
        end

        raw_potency = item["potency"].to_s.strip
        unless raw_potency.match?(POTENCY_PATTERN)
          Rails.logger.warn("Vision: rejecting #{remedy_name.inspect} non-canonical potency=#{raw_potency.inspect} scale=#{raw_scale}")
          next
        end

        matched = RemedyDictionary.find_match(remedy_name)
        remedy_name = matched if matched

        {
          remedy_name: remedy_name,
          potency: raw_potency,
          scale: raw_scale,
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
      # Find the last complete JSON object in a truncated array. rindex("},")
      # points at the closing brace of the last *complete* object, so the slice
      # text[0..last_complete] already ends in that "}" — we only need to append
      # the array terminator. (Appending "}]" here would double the brace and
      # fail to parse, silently discarding every recovered tube.)
      last_complete = text.rindex("},")
      if last_complete
        truncated = text[0..last_complete] + "]"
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

    # Normalize the common non-array response shapes some models emit despite
    # the "return ONLY a JSON array" instruction: a wrapper object
    # ({"tubes":[...]}), or a single tube object. Logs when it coerces so
    # contract drift stays observable.
    def coerce_to_array(parsed)
      return parsed if parsed.is_a?(Array)
      return [] unless parsed.is_a?(Hash)

      %w[tubes items results remedies data].each do |key|
        if parsed[key].is_a?(Array)
          Rails.logger.warn("Vision: unwrapped tube array from #{key.inspect} wrapper")
          return parsed[key]
        end
      end

      if parsed["remedy_name"].present?
        Rails.logger.warn("Vision: coerced single tube object into a one-element array")
        return [ parsed ]
      end

      sole_array = parsed.values.find { |v| v.is_a?(Array) }
      if sole_array
        Rails.logger.warn("Vision: unwrapped sole array value from response object")
        return sole_array
      end

      []
    end

    def build_messages(base64_image)
      mime_type = base64_image.start_with?("/9j") ? "image/jpeg" : "image/png"
      [
        {
          role: "user",
          content: [
            { type: "text", text: prompt },
            { type: "image_url", image_url: { url: "data:#{mime_type};base64,#{base64_image}" } }
          ]
        }
      ]
    end

    # Adapters can override to append provider-specific guidance.
    def prompt
      PROMPT
    end
  end
end
