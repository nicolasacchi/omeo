require "test_helper"

class Vision::AdapterTest < ActiveSupport::TestCase
  setup { @orig = ENV["VISION_PROVIDER"] }
  teardown { ENV["VISION_PROVIDER"] = @orig }

  test "defaults to GlmAdapter when VISION_PROVIDER is unset" do
    ENV.delete("VISION_PROVIDER")
    assert_instance_of Vision::GlmAdapter, Vision::Adapter.instance
  end

  test "selects GlmAdapter for glm" do
    ENV["VISION_PROVIDER"] = "glm"
    assert_instance_of Vision::GlmAdapter, Vision::Adapter.instance
  end

  test "selects KimiAdapter for kimi" do
    ENV["VISION_PROVIDER"] = "kimi"
    assert_instance_of Vision::KimiAdapter, Vision::Adapter.instance
  end

  test "selects OpenaiCompatibleAdapter for openai_compatible" do
    ENV["VISION_PROVIDER"] = "openai_compatible"
    assert_instance_of Vision::OpenaiCompatibleAdapter, Vision::Adapter.instance
  end

  test "falls back to GlmAdapter for an unknown provider" do
    ENV["VISION_PROVIDER"] = "garbage-value"
    assert_instance_of Vision::GlmAdapter, Vision::Adapter.instance
  end
end
