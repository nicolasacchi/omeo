require "test_helper"

class RemedyNormalizerTest < ActiveSupport::TestCase
  test "normalizes titlecase" do
    assert_equal "Belladonna", RemedyNormalizer.normalize("belladonna")
    assert_equal "Arnica Montana", RemedyNormalizer.normalize("arnica montana")
  end

  test "expands abbreviations" do
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Nux Vom.")
    assert_equal "Belladonna", RemedyNormalizer.normalize("Bell.")
    assert_equal "Arnica Montana", RemedyNormalizer.normalize("Arn.")
  end

  test "strips whitespace" do
    assert_equal "Belladonna", RemedyNormalizer.normalize("  Belladonna  ")
  end

  test "returns nil for blank input" do
    assert_nil RemedyNormalizer.normalize("")
    assert_nil RemedyNormalizer.normalize(nil)
  end

  test "handles Telegram autocorrect victims (Mix/Mux → Nux Vomica)" do
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Mix")
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("mix vomica")
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Mux")
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Mux Vomica")
  end

  test "logs an audit line when an abbreviation rewrites the input" do
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    RemedyNormalizer.normalize("Mix Vomica")
    assert_match(/RemedyNormalizer: "Mix Vomica" → "Nux Vomica"/, io.string)
  ensure
    Rails.logger = original
  end
end
