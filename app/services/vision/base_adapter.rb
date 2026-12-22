module Vision
  # The label-reading prompt and the parsing of the model's answer.
  class BaseAdapter
    CANONICAL_SCALES = %w[CH K LM DH D X].freeze
    POTENCY_PATTERN = /\A(?:\d{1,4}|MK|XMK|LMK|1M|10M|CM|MM)\z/.freeze
    # Korsakov high potencies as labels and models write them => our potency code
    # (always scale K).
    KORSAKOV_CODES = {
      "MK" => "MK", "1MK" => "MK",
      "XMK" => "XMK", "10MK" => "XMK",
      "LMK" => "LMK", "50MK" => "LMK"
    }.freeze
    POTENCY_WITH_SCALE = /\A(.+?)(CH|LM|DH|K|D|X)\z/
    VALID_TUBE_TYPES = %w[granules globuli].freeze
    DEFAULT_CONFIDENCE = 0.5
    # Sentinel returned internally by parse_json_lenient when neither a direct
    # JSON.parse, a prose/fence-stripped reparse, nor truncated-JSON salvage
    # produced anything usable. Distinct from a legitimate Ruby `nil` (e.g. the
    # model literally returned the JSON literal `null`), which coerce_to_array
    # already treats as "found nothing" rather than an error.
    UNPARSEABLE = Object.new.freeze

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
      - If the brand is unreadable, use null
      - Include partially obscured tubes with lower confidence
      - If the image contains no homeopathic remedy tubes, return exactly []

      ## OUTPUT FORMAT
      Return ONLY a valid JSON array. No markdown, no explanation, no preamble.

      Example output for 3 tubes:
      [{"remedy_name":"Arnica Montana","potency":"30","scale":"CH","brand":"Boiron","tube_type":"granules","confidence":0.9},{"remedy_name":"Nux Vomica","potency":"200","scale":"K","brand":"Cemon Dynamis","tube_type":"granules","confidence":0.8},{"remedy_name":"Belladonna","potency":"5","scale":"CH","brand":"Boiron","tube_type":"globuli","confidence":0.7}]

      ## FIELD PARSING RULES
      - `scale` MUST be one of these canonical letters (uppercase): CH, K, LM, DH, D, X.
      - `potency` is the dilution number/code: integers (5, 9, 30, 200), or high-potency codes (1M, 10M, CM, MM, MK, XMK, LMK).
      - A tube label like "Nux Vomica 1M K Boiron" parses as `potency="1M", scale="K"` — never concatenate potency and scale into a single field.
      - A tube label with only a high-potency code and no separate scale letter (e.g. just "MK", "XMK", "LMK") defaults to `scale="K"` (Korsakov is the convention for these codes); set `potency` to the code itself.
      - NEVER emit a tube entry without BOTH `potency` AND `scale`. If you cannot read either, OMIT the entire tube — do not guess, do not return null.

      ## EXAMPLES
        "Nux Vomica 1M K"      → {"potency":"1M",  "scale":"K"}
        "Belladonna 30 CH"     → {"potency":"30",  "scale":"CH"}
        "Sulphur MK"           → {"potency":"MK",  "scale":"K"}
        "Lycopodium XMK"       → {"potency":"XMK", "scale":"K"}
        "Arnica 200 K"         → {"potency":"200", "scale":"K"}
    PROMPT

    private

    # A parsed empty array means "the model found no tubes". Content that no
    # fallback below can turn into JSON (garbled, truncated or blank) is a failed
    # answer and raises, so it can never pass for an empty tray. Items with a bad
    # name, scale or potency are skipped one by one.
    def parse_response(raw_text)
      items = parse_json_lenient(strip_fences(raw_text.to_s.strip))
      if items.equal?(UNPARSEABLE)
        Rails.logger.error("Vision: unparseable answer (first 500): #{raw_text.to_s.first(500).inspect}")
        raise Vision::TransientError, "unparseable vision content"
      end

      items = coerce_to_array(items)
      return [] unless items.is_a?(Array)

      items.filter_map do |item|
        next unless item.is_a?(Hash)

        remedy_name = item["remedy_name"].to_s.strip.first(120)
        next if remedy_name.blank?

        potency, scale = canonical_dilution(item["potency"], item["scale"])
        unless CANONICAL_SCALES.include?(scale) && potency.match?(POTENCY_PATTERN)
          Rails.logger.warn("Vision: rejecting #{remedy_name.inspect} non-canonical potency=#{item["potency"].inspect} scale=#{item["scale"].inspect}")
          next
        end

        matched = RemedyDictionary.find_match(remedy_name)
        remedy_name = matched if matched

        {
          remedy_name: remedy_name,
          potency: potency,
          scale: scale,
          brand: clamp_brand(item["brand"]),
          tube_type: clamp_tube_type(item["tube_type"]),
          confidence: clamp_confidence(item["confidence"])
        }
      end
    end

    # Models often put a high-potency code in the scale ("10" + "MK") or leave the
    # scale glued to the potency ("30CH"). Returns [ potency, scale ] in our
    # notation where the reading is unambiguous; anything else (such as "30CH" +
    # "K") comes back non-canonical for the caller to reject.
    def canonical_dilution(raw_potency, raw_scale)
      potency, scale = [ raw_potency, raw_scale ].map { |raw| raw.to_s.gsub(/[[:space:]]+/, "").upcase }

      if scale.empty? || scale == "K"
        code = KORSAKOV_CODES[potency]
        return [ code, "K" ] if code
      end
      return potency.match(POTENCY_WITH_SCALE)&.captures || [ potency, scale ] if scale.empty?

      potency = potency.delete_suffix(scale)
      code = KORSAKOV_CODES["#{potency}#{scale}"] if scale.end_with?("MK")
      code ? [ code, "K" ] : [ potency, scale ]
    end

    def strip_fences(text)
      text.gsub(/\A```(?:json)?\s*/, "").gsub(/\s*```\z/, "")
    end

    # Strict parse, then two best-effort fallbacks, before giving up:
    #   1. Direct JSON.parse of the (anchor-fence-stripped) text.
    #   2. The model sometimes wraps valid JSON in prose and/or a code fence
    #      that isn't anchored at the very start/end of the string (e.g. "Here
    #      you go:\n```json\n[...]\n```"), which the anchored strip above
    #      can't remove. Slice from the first "[" or "{" to the last matching
    #      "]" or "}" and retry — this drops leading/trailing prose and fence
    #      markers while leaving genuinely truncated JSON (which has no
    #      matching close) untouched.
    #   3. Truncated-response salvage: recovers whole objects from a response
    #      cut off mid-write.
    # Returns UNPARSEABLE (never raises) when all three fail, so the caller
    # decides the empty-vs-error taxonomy.
    def parse_json_lenient(text)
      JSON.parse(text)
    rescue JSON::ParserError
      sliced = slice_to_outer_brackets(text)
      if sliced && sliced != text
        begin
          return JSON.parse(sliced)
        rescue JSON::ParserError
          # fall through to salvage
        end
      end

      salvaged = salvage_truncated_json(text)
      salvaged.nil? ? UNPARSEABLE : salvaged
    end

    def slice_to_outer_brackets(text)
      start_idx = [ text.index("["), text.index("{") ].compact.min
      return nil unless start_idx

      close_char = text[start_idx] == "[" ? "]" : "}"
      end_idx = text.rindex(close_char)
      return nil unless end_idx && end_idx > start_idx

      text[start_idx..end_idx]
    end

    def salvage_truncated_json(text)
      # If the response was truncated exactly after the last complete object
      # — only the outer array's closing "]" is missing — appending it parses
      # cleanly and keeps every recovered tube, including the last one.
      begin
        return JSON.parse(text + "]")
      rescue JSON::ParserError
        # fall through to the harder recovery below
      end

      # Otherwise find the last complete JSON object in a truncated array.
      # rindex("},") points at the closing brace of the last *complete*
      # object, so the slice text[0..last_complete] already ends in that "}"
      # — we only need to append the array terminator. (Appending "}]" here
      # would double the brace and fail to parse, silently discarding every
      # recovered tube.)
      last_complete = text.rindex("},")
      if last_complete
        truncated = text[0..last_complete] + "]"
        Rails.logger.warn("Salvaging truncated JSON: cut at position #{last_complete}, attempting parse")
        begin
          return JSON.parse(truncated)
        rescue JSON::ParserError => e
          Rails.logger.error("Salvage parse also failed: #{e.message}")
          return nil
        end
      end

      Rails.logger.error("Cannot salvage truncated JSON")
      nil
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

    # Confidence must end up a Float in [0.0, 1.0]. Models occasionally emit
    # out-of-range numbers (e.g. "9" meaning "very sure") or non-numeric
    # strings (e.g. "high") despite the prompt's explicit "0.0 to 1.0" spec;
    # clamp the former, default the latter rather than let either through or
    # blow up the caller.
    def clamp_confidence(raw)
      Float(raw).clamp(0.0, 1.0)
    rescue ArgumentError, TypeError
      DEFAULT_CONFIDENCE
    end

    # Brand must be a plain string (some models emit a nested object or an
    # array instead of the expected free-text manufacturer name). Cap length
    # generously so a run-on/garbled value can't bloat storage.
    def clamp_brand(raw)
      return nil unless raw.is_a?(String)
      raw.strip.first(100).presence
    end

    def clamp_tube_type(raw)
      VALID_TUBE_TYPES.include?(raw) ? raw : "granules"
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
