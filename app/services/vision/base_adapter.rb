module Vision
  # The label-reading prompt and the parsing of the model's answer.
  class BaseAdapter
    CANONICAL_SCALES = Tube::SCALES
    # Sentinel returned internally by parse_json_lenient when neither a direct
    # parse, a prose/fence-stripped reparse, nor truncated-JSON salvage
    # produced anything usable. Distinct from a legitimate Ruby `nil` (e.g. the
    # model literally returned the JSON literal `null`), which coerce_to_array
    # already treats as "found nothing" rather than an error.
    UNPARSEABLE = Object.new.freeze

    PROMPT = <<~PROMPT
      You are an expert homeopathic remedy label reader. Your task is to identify and extract data from EVERY visible tube in this photo.

      ## APPROACH
      First, scan the entire image to count all tubes. Then extract details for each one systematically, left to right, top to bottom. Do not skip tubes that are hard to read.

      ## FIELDS TO EXTRACT
      For each tube, extract these fields:
      - remedy_name: the Latin name on the label (e.g. "Belladonna", "Arnica Montana", "Nux Vomica")
      - potency: the number/code (e.g. "5", "9", "30", "200", "MK", "XMK"). Split from scale.
      - scale: the dilution scale after the potency number (e.g. "CH", "K", "LM", "DH")
      - brand: the manufacturer (see visual cues below)
      - tube_type: "granules" (standard tubes) or "globuli" (smaller dose tubes)
      - confidence: a number from 0.0 to 1.0 (NOT a string). Lower if blurry or angled.
      - note: only if something can't be read: a few words on what is visible (partial digits, cap colour, sticker over the label)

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
      [{"remedy_name":"Arnica Montana","potency":"30","scale":"CH","brand":"Boiron","tube_type":"granules","confidence":0.9},{"remedy_name":"Nux Vomica","potency":"200","scale":"K","brand":"Cemon Dynamis","tube_type":"granules","confidence":0.8},{"remedy_name":"Belladonna","potency":null,"scale":"CH","brand":"Boiron","tube_type":"globuli","confidence":0.4,"note":"number under a price sticker, blue cap"}]

      ## FIELD PARSING RULES
      - `scale` MUST be one of these canonical letters (uppercase): CH, K, LM, DH, D, X.
      - `potency` is the dilution number/code: integers (5, 9, 30, 200), or high-potency codes (1M, 10M, CM, MM, MK, XMK, LMK).
      - A tube label like "Nux Vomica 1M K Boiron" parses as `potency="1M", scale="K"` — never concatenate potency and scale into a single field.
      - A tube label with only a high-potency code and no separate scale letter (e.g. just "MK", "XMK", "LMK") defaults to `scale="K"` (Korsakov is the convention for these codes); set `potency` to the code itself.
      - NEVER guess. If you can't read the potency or scale, still return the tube, with null for exactly what you can't read and a `note`.
      - Name only partly readable: write that part, add `"unclear": true` and a `note`. Name unreadable but clearly a remedy tube: `"remedy_name": "?"` and a `note`.
      - Leave out only a tube cut off by the edge of the photo with neither name nor potency readable (neighbouring photos show it whole).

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
    # answer and raises, so it can never pass for an empty tray. Items without a
    # name are skipped one by one.
    def parse_response(raw_text)
      items = parse_json_lenient(strip_fences(raw_text.to_s.strip))
      if items.equal?(UNPARSEABLE)
        Rails.logger.error("Vision: unparseable answer (first 500): #{raw_text.to_s.first(500).inspect}")
        raise Vision::TransientError, "unparseable vision content"
      end

      items = coerce_to_array(items)
      return [] unless items.is_a?(Array)

      items.filter_map { |item| reading_for(item) if item.is_a?(Hash) }
    end

    # Without a readable name, potency and scale the tube is an unclear reading. A
    # potency or scale we can't use is dropped, but its text stays in the note as
    # a hint for whoever reads the tube later.
    def reading_for(item)
      name = item["remedy_name"]
      unless name.is_a?(String) && name.present?
        Rails.logger.warn("Vision: skipping a tube without a name, potency=#{item["potency"].inspect} scale=#{item["scale"].inspect}")
        return
      end

      tube = Tube.new(item)
      return tube.to_h if tube.identified?

      Tube.new(item.merge("unclear" => true, "note" => note_with_dropped_text(item, tube.to_h))).to_h
    end

    def note_with_dropped_text(item, reading)
      if Tube::DILUTION_FIELDS.any? { |field| item[field].present? && reading[field.to_sym].nil? }
        raw_text = "\"#{item.values_at(*Tube::DILUTION_FIELDS).compact_blank.join(" ")}\""
      end
      [ raw_text, (item["note"] if item["note"].is_a?(String)) ].compact_blank.join(", ")
    end

    def strip_fences(text)
      text.gsub(/\A```(?:json)?\s*/, "").gsub(/\s*```\z/, "")
    end

    # Direct parse, then two best-effort fallbacks, before giving up:
    #   1. Direct parse of the (anchor-fence-stripped) text.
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
      Llm::AnswerJson.parse(text)
    rescue JSON::ParserError
      sliced = slice_to_outer_brackets(text)
      if sliced && sliced != text
        begin
          return Llm::AnswerJson.parse(sliced)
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
        return Llm::AnswerJson.parse(text + "]")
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
          return Llm::AnswerJson.parse(truncated)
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
