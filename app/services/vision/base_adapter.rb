module Vision
  class BaseAdapter
    CANONICAL_SCALES = %w[CH K LM DH D X].freeze
    POTENCY_PATTERN = /\A(?:\d{1,4}|MK|XMK|LMK|1M|10M|CM|MM)\z/.freeze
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
      - If a field is unreadable, use null
      - Include partially obscured tubes with lower confidence
      - If the image contains no homeopathic remedy tubes, return exactly []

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
    #
    # `started_at:` is an optional Process.clock_gettime(Process::CLOCK_MONOTONIC)
    # captured by the caller right before issuing the HTTP request; base_adapter
    # has no visibility into the request's wall-clock time on its own, so
    # elapsed_ms is only logged when a caller supplies it.
    def handle_vision_response(response, provider_label, max_logged: 200, started_at: nil)
      elapsed_ms = started_at ? ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round : nil

      if response.success?
        content = response.body.dig("choices", 0, "message", "content")
        Rails.logger.info("Vision API (#{provider_label}) returned #{content.to_s.bytesize} bytes (first #{max_logged}): #{content&.first(max_logged)&.gsub(/[[:cntrl:]]/, ' ')}")

        usage = response.body.is_a?(Hash) ? response.body["usage"] : nil
        if usage.is_a?(Hash) || elapsed_ms
          Rails.logger.info(
            "vision.usage provider=#{provider_label} " \
            "prompt_tokens=#{usage&.dig('prompt_tokens').inspect} " \
            "completion_tokens=#{usage&.dig('completion_tokens').inspect} " \
            "total_tokens=#{usage&.dig('total_tokens').inspect} " \
            "elapsed_ms=#{elapsed_ms.inspect}"
          )
        end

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

    # A blank/empty response body means "the model genuinely found nothing" —
    # that always returns []. Non-blank content that can't be turned into a
    # usable JSON array/object by any of the fallbacks below is a different
    # thing entirely (garbled or truncated output) and must NOT be conflated
    # with an empty tray, or ProcessScanJob's retry_on(Vision::TransientError)
    # never kicks in and a salvageable failure silently looks like success.
    # Per-item validation failures (bad scale/potency/blank name) stay
    # item-level skips — only a total parse failure raises.
    def parse_response(raw_text)
      cleaned = strip_fences(raw_text.to_s.strip)
      return [] if cleaned.blank?

      items = parse_json_lenient(cleaned)
      raise Vision::TransientError, "unparseable vision content" if items.equal?(UNPARSEABLE)

      items = coerce_to_array(items)
      return [] unless items.is_a?(Array)

      items.filter_map do |item|
        next unless item.is_a?(Hash)

        remedy_name = item["remedy_name"].to_s.strip.first(120)
        next if remedy_name.blank?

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
          brand: clamp_brand(item["brand"]),
          tube_type: clamp_tube_type(item["tube_type"]),
          confidence: clamp_confidence(item["confidence"])
        }
      end
    rescue Vision::TransientError
      raise
    rescue => e
      Rails.logger.error("Vision API response parse error: #{e.class} #{e.message}\nRaw: #{raw_text&.first(500)}")
      []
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
      return JSON.parse(text)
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
