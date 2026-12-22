module Vision
  # Reads tube labels with the first provider in the chain that returns a
  # parseable answer. An empty array is an answer ("no tubes"), not a failure.
  class Adapter < BaseAdapter
    # Real trays take 5-20 s. Past this the next provider is the faster way out,
    # and three job attempts must fit in ReapStuckScanSessionsJob::STUCK_AFTER.
    READ_TIMEOUT = 90

    # "provider/model" behind the last answer; nil when nobody answered.
    attr_reader :answered_by

    def self.instance
      new
    end

    def analyze(base64_image)
      @answered_by = nil
      chain = Llm::Provider.chain
      raise ApiError, "no LLM provider configured" if chain.empty?

      messages = build_messages(base64_image)
      failures = []

      chain.each do |provider|
        content = Llm::Client.new(provider).complete(kind: :vision, messages: messages, read_timeout: READ_TIMEOUT)
        items = parse_response(content)
        @answered_by = "#{provider.name}/#{provider.model(:vision)}"
        return items
      rescue Llm::Client::Error, TransientError => e
        Rails.logger.warn("Vision::Adapter: #{provider.name} failed: #{e.message}")
        failures << e
      end

      retryable = failures.any? { |e| e.is_a?(Llm::Client::TransientError) || e.is_a?(TransientError) }
      error_class = retryable ? TransientError : ApiError
      raise error_class, failures.map(&:message).join("; ")
    rescue Llm::Provider::UnknownProviderError => e
      raise ApiError, e.message
    end
  end
end
