module Llm
  # An OpenAI-compatible chat-completions endpoint. Keys and model overrides are
  # read from ENV on demand, so inspecting or logging a provider never exposes a
  # secret.
  class Provider < Data.define(:name, :url, :text_model, :vision_model, :extra_body)
    class UnknownProviderError < ArgumentError; end

    DEFAULT_ORDER = "openrouter,lumo"

    # Configured providers in failover order (LLM_PROVIDERS), skipping those
    # without a key.
    def self.chain
      names = (ENV["LLM_PROVIDERS"].presence || DEFAULT_ORDER).split(",").map { |name| name.strip.downcase }
      names.reject(&:empty?).uniq.map { |name| find(name) }.select(&:api_key)
    end

    def self.find(name)
      REGISTRY.fetch(name) do
        raise UnknownProviderError, "Unknown LLM provider #{name.inspect} in LLM_PROVIDERS (known: #{REGISTRY.keys.join(", ")})"
      end
    end

    def api_key
      ENV["#{name.upcase}_API_KEY"].to_s.strip.presence
    end

    # kind is :text or :vision.
    def model(kind)
      ENV["#{name.upcase}_#{kind.upcase}_MODEL"].presence || public_send(:"#{kind}_model")
    end

    REGISTRY = [
      new(
        name: "openrouter",
        url: "https://openrouter.ai/api/v1/chat/completions",
        text_model: "nvidia/nemotron-3.5-super-vl:free",
        vision_model: "nvidia/nemotron-3.5-super-vl:free",
        # A reasoning model: at the default effort a call takes minutes.
        extra_body: { reasoning: { effort: "low" } }.freeze
      ),
      new(
        name: "lumo",
        url: "https://lumo-api.proton.me/v1/chat/completions",
        text_model: "lumo-max",
        vision_model: "lumo-max",
        extra_body: {}.freeze
      )
    ].index_by(&:name).freeze
  end
end
