module Vision
  # Moonshot AI's Kimi K2.6 — native multimodal MoE, OpenAI-compatible.
  # Tuned defaults assume instant (non-thinking) mode for fast tube-OCR.
  #
  # Empirical findings (4-round bench on a 48-tube tray, see commit history):
  # - Instant mode (`thinking.type=disabled`) is required; thinking mode
  #   exhausts 16K tokens on reasoning_content with no JSON output.
  # - Moonshot enforces fixed temperatures: 0.6 instant, 1.0 thinking.
  #   Set VISION_TEMPERATURE=0.6 in env.
  # - The strict-fields suffix below dropped partial extractions (rows missing
  #   potency/scale) from 9 to 0 in the 50-item baseline run.
  # - Chain-of-thought, tile-based scanning, json_object format, and
  #   tool-calling tested but produced no measurable quality gain.
  class KimiAdapter < OpenaiCompatibleAdapter
    PROMPT_SUFFIX = <<~ADD

      ## STRICT FIELD RULES
      - NEVER emit a tube entry without BOTH `potency` AND `scale` populated.
      - If a tube shows only a high-potency code like "MK", "XMK", "LMK", "1M", "10M", "CM", "MM": set BOTH `potency` and `scale` to that same code.
      - `scale` MUST be one of: CH, K, LM, DH, D, X, MK, XMK, LMK, 1M, 10M, CM, MM, M (uppercase).
      - If you cannot read either field, OMIT the entire tube. Do not guess; do not return null.

      Scale codes recap: CH K LM DH D X MK XMK LMK 1M 10M CM MM

      ## CALIBRATION EXAMPLES (do NOT include these in your output — they are reference only)
        {"remedy_name":"Arnica Montana","potency":"30","scale":"CH","brand":"Boiron","tube_type":"granules","confidence":0.95}
        {"remedy_name":"Lycopodium Clavatum","potency":"XMK","scale":"XMK","brand":"Cemon Dynamis","tube_type":"granules","confidence":0.85}
        {"remedy_name":"Ignatia Amara","potency":"30","scale":"CH","brand":"UNDA","tube_type":"granules","confidence":0.85}

      Use canonical Latin remedy names ("Calcarea Carbonica", not "Calcium Carb. Hahn." nor "Calcarea Carb").
    ADD

    def prompt
      PROMPT + PROMPT_SUFFIX
    end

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
