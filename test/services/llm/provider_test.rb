require "test_helper"
require_relative "http_stub"

class Llm::ProviderTest < ActiveSupport::TestCase
  include LlmHttpStub

  def chain_names
    Llm::Provider.chain.map(&:name)
  end

  test "tries openrouter before lumo by default" do
    assert_equal %w[openrouter lumo], chain_names
  end

  test "LLM_PROVIDERS sets the order and tolerates spaces, case and repeats" do
    ENV["LLM_PROVIDERS"] = " Lumo, openrouter,,lumo"
    assert_equal %w[lumo openrouter], chain_names
  end

  test "a blank LLM_PROVIDERS means the default order" do
    ENV["LLM_PROVIDERS"] = ""
    assert_equal %w[openrouter lumo], chain_names
  end

  test "skips providers whose key is missing or blank" do
    ENV["OPENROUTER_API_KEY"] = " "
    assert_equal %w[lumo], chain_names

    ENV.delete("LUMO_API_KEY")
    assert_empty chain_names
  end

  test "an unknown provider name raises an error naming it" do
    ENV["LLM_PROVIDERS"] = "openrouter,acme"
    error = assert_raises(Llm::Provider::UnknownProviderError) { Llm::Provider.chain }
    assert_match(/"acme"/, error.message)
  end

  test "a model override applies to one kind of one provider" do
    ENV["OPENROUTER_VISION_MODEL"] = "some/vision-model"
    openrouter, lumo = Llm::Provider.chain

    assert_equal "some/vision-model", openrouter.model(:vision)
    assert_equal "nvidia/nemotron-3.5-super-vl:free", openrouter.model(:text)
    assert_equal "lumo-max", lumo.model(:vision)
  end

  test "inspecting a provider does not reveal its key" do
    assert_no_match(/#{OPENROUTER_KEY}/, Llm::Provider.chain.first.inspect)
  end
end
