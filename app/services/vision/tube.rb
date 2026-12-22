module Vision
  # One tube as read from its label, by the app's vision model or by an API
  # caller, in our notation. `raw` has the keys in FIELDS, all as given.
  #
  # The vision path only skips tubes it can't identify and cleans up sloppy side
  # fields; an API caller can correct its input, so `errors` names every bad one.
  class Tube
    FIELDS = %w[remedy_name potency scale brand tube_type confidence estimated_granules].freeze
    DILUTION_FIELDS = %w[potency scale].freeze

    SCALES = %w[CH K LM DH D X].freeze
    POTENCY_PATTERN = /\A(?:\d{1,4}|MK|XMK|LMK|1M|10M|CM|MM)\z/
    # Korsakov high potencies as labels and models write them => our potency code
    # (always scale K).
    KORSAKOV_CODES = {
      "MK" => "MK", "1MK" => "MK",
      "XMK" => "XMK", "10MK" => "XMK",
      "LMK" => "LMK", "50MK" => "LMK"
    }.freeze
    POTENCY_WITH_SCALE = /\A(.+?)(CH|LM|DH|K|D|X)\z/
    TUBE_TYPES = %w[granules globuli].freeze
    DEFAULT_CONFIDENCE = 0.5
    MAX_NAME_LENGTH = 120
    MAX_BRAND_LENGTH = 100
    GRANULES = 1..2000

    attr_reader :potency, :scale

    def initialize(raw)
      @raw = raw
      @potency, @scale = canonical_dilution(raw["potency"], raw["scale"])
    end

    def identified?
      raw_name.present? && valid_potency? && valid_scale?
    end

    # The normalized reading. Only meaningful for an identified tube.
    def to_h
      {
        remedy_name: RemedyDictionary.find_match(raw_name) || raw_name,
        potency: potency,
        scale: scale,
        brand: brand,
        tube_type: TUBE_TYPES.include?(@raw["tube_type"]) ? @raw["tube_type"] : "granules",
        confidence: confidence&.clamp(0.0, 1.0) || DEFAULT_CONFIDENCE
      }
    end

    # Never estimated by the vision model; nil means the brand's usual content.
    def estimated_granules
      @raw["estimated_granules"]
    end

    # { field => message } for every value a caller has to correct.
    def errors
      {
        "remedy_name" => ("must be text of 1 to #{MAX_NAME_LENGTH} characters" unless valid_name?),
        "potency" => ("must be a number of up to 4 digits or one of MK, XMK, LMK, 1M, 10M, CM, MM" unless valid_potency?),
        "scale" => ("must be one of #{SCALES.join(", ")}" unless valid_scale?),
        "brand" => ("must be text of at most #{MAX_BRAND_LENGTH} characters" unless valid_brand?),
        "tube_type" => ("must be one of #{TUBE_TYPES.join(", ")}" unless @raw["tube_type"].nil? || TUBE_TYPES.include?(@raw["tube_type"])),
        "confidence" => ("must be a number from 0 to 1" unless @raw["confidence"].nil? || confidence&.between?(0, 1)),
        "estimated_granules" => ("must be a whole number from #{GRANULES.min} to #{GRANULES.max}" unless valid_granules?)
      }.compact
    end

    private

    def raw_name
      @raw["remedy_name"].to_s.strip.first(MAX_NAME_LENGTH)
    end

    # Some models emit a nested object or an array instead of the plain name.
    def brand
      @raw["brand"].strip.first(MAX_BRAND_LENGTH).presence if @raw["brand"].is_a?(String)
    end

    # nil when it isn't a number: models occasionally answer "high".
    def confidence
      Float(@raw["confidence"])
    rescue ArgumentError, TypeError
      nil
    end

    def valid_name?
      name = @raw["remedy_name"]
      name.is_a?(String) && name.present? && name.strip.length <= MAX_NAME_LENGTH
    end

    def valid_potency? = potency.match?(POTENCY_PATTERN)
    def valid_scale? = SCALES.include?(scale)

    def valid_brand?
      brand = @raw["brand"]
      brand.nil? || (brand.is_a?(String) && brand.strip.length <= MAX_BRAND_LENGTH)
    end

    def valid_granules?
      estimated_granules.nil? || (estimated_granules.is_a?(Integer) && GRANULES.cover?(estimated_granules))
    end

    # Models often put a high-potency code in the scale ("10" + "MK") or leave the
    # scale glued to the potency ("30CH"). Returns [ potency, scale ] in our
    # notation where the reading is unambiguous; anything else (such as "30CH" +
    # "K") comes back non-canonical and is invalid.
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
  end
end
