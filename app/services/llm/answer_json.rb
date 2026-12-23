module Llm
  # Parses JSON written by a model. Models repeat a key or add a comment now and
  # then; the strict defaults of JSON.parse would throw the whole answer away.
  # The last value of a repeated key wins.
  module AnswerJson
    OPTIONS = { allow_duplicate_key: true, allow_comments: true }.freeze

    # Raises JSON::ParserError when the text is not JSON.
    def self.parse(text)
      JSON.parse(text, **OPTIONS)
    end
  end
end
