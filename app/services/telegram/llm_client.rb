module Telegram
  # Text completions for the AI router: the first provider in the chain that
  # answers wins.
  class LlmClient
    # Runs inside a Telegram webhook request, so give up on a slow provider early.
    READ_TIMEOUT = 12

    # "provider/model" behind the last answer; nil when nobody answered.
    attr_reader :answered_by

    # Returns the assistant's content String, or :timeout / :error (by the last
    # failure) when no provider answered. Never raises.
    def chat(messages)
      @answered_by = nil
      failure = nil

      Llm::Provider.chain.each do |provider|
        content = Llm::Client.new(provider).complete(kind: :text, messages: messages, read_timeout: READ_TIMEOUT)
        @answered_by = "#{provider.name}/#{provider.model(:text)}"
        return content
      rescue Llm::Client::Error => e
        Rails.logger.warn("Telegram::LlmClient: #{e.message}")
        failure = e
      end

      Rails.logger.error("Telegram::LlmClient: no LLM provider configured") unless failure
      failure.is_a?(Llm::Client::TimeoutError) ? :timeout : :error
    rescue Llm::Provider::UnknownProviderError => e
      Rails.logger.error("Telegram::LlmClient: #{e.message}")
      :error
    end
  end
end
