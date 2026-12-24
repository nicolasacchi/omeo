module Telegram
  # Answers a text with the family's remedies it names. It only reads: nothing
  # written in the chat changes the stock.
  class StockLookup
    MAX_QUERY_LENGTH = 100
    MAX_LINES = 30
    # Up to this many remedies, each also says where it is and when it expires.
    MAX_DETAILED = 5
    MAX_SIMILAR = 5
    # "30ch", or one part of "30 CH" or "MK K" (TubeReading::SCALES).
    DILUTION_WORD = /\d|\A(?:[XL]?MK|CM|MM|CH|K|LM|DH|D|X)\z/i
    # Shorter words are too close to each other to guess.
    MIN_WORD_LENGTH = 4

    def initialize(family, text, locale:)
      @family = family
      @query = text.first(MAX_QUERY_LENGTH).gsub(/\p{C}/, " ").squish
      @locale = locale
    end

    def answer
      return t("empty") if @family.remedies.empty?

      found = matches
      total = found.count
      return no_match if total.zero?

      lines = found.order(:name, :id).limit(MAX_LINES).map { |remedy| describe(remedy, detailed: total <= MAX_DETAILED) }
      lines << t("more", count: total - MAX_LINES) if total > MAX_LINES
      lines.join("\n")
    end

    private

    # As in the inventory's search box; if that finds nothing, the text may be
    # misspelt or abbreviated as on a label.
    def matches
      found = @family.remedies.search(@query)
      return found if found.exists? || known_name.nil?

      dilution = @query.split.grep(DILUTION_WORD).join(" ")
      same_name.search(dilution)
    end

    # nil when it isn't certain which remedy is meant.
    def known_name
      return @known_name if defined?(@known_name)

      @known_name = RemedyDictionary.find_match(@query)
    end

    def same_name = @family.remedies.named(known_name)

    def describe(remedy, detailed:)
      line = t("remedy", name: escape(remedy.display_name), remaining: remedy.remaining_granules,
        total: remedy.total_granules, percent: remedy.fill_percentage.to_i)
      line = "#{line} #{t("low")}" if remedy.low_stock?(@family.low_stock_threshold_percent)
      return line unless detailed

      [ line, (t("location", location: escape(remedy.location)) if remedy.location), expiry(remedy) ].compact.join("\n")
    end

    def expiry(remedy)
      return unless remedy.expires_on

      t(remedy.expired? ? "expired" : "expires", date: remedy.expires_on.strftime(t("date_format")))
    end

    def no_match
      similar = similar_in_stock
      [
        t("none", query: escape(@query)),
        (t("similar", names: escape(similar.join(", "))) if similar.any?),
        t("changes")
      ].compact.join("\n")
    end

    # Other dilutions of the remedy meant, else the names closest to a typed word.
    def similar_in_stock
      others = known_name ? same_name.order(:name, :id).limit(MAX_SIMILAR).map(&:display_name) : []
      return others if others.any?

      ranked = @family.remedies.distinct.pluck(:name).filter_map do |name|
        distance = distance_to(name)
        [ distance, name ] if distance
      end
      ranked.min(MAX_SIMILAR).map(&:last)
    end

    # Edits between the closest typed word and word of the name; nil when none are close.
    def distance_to(name)
      name.downcase.split(/[\s-]+/).product(typed_words).filter_map { |word, typed|
        next 0 if word.start_with?(typed)

        distance = RemedyDictionary.levenshtein(typed, word)
        distance if distance <= (typed.length < 6 ? 1 : 2)
      }.min
    end

    def typed_words
      @typed_words ||= @query.downcase.split.select { |word| word.length >= MIN_WORD_LENGTH }.grep_v(DILUTION_WORD)
    end

    def escape(text) = TelegramNotifier.escape_html(text)

    def t(key, **args)
      I18n.t("telegram.stock.#{key}", locale: @locale, raise: true, **args)
    end
  end
end
