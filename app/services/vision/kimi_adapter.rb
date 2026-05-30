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

    # Instant mode is mandatory for Kimi (thinking mode burns the token budget
    # on reasoning_content and returns no JSON → every scan silently empty).
    # Default to disabled; only an explicit VISION_THINKING=enabled opts in.
    def thinking_disabled?
      ENV["VISION_THINKING"] != "enabled"
    end
  end
end
