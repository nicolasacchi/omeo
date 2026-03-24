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
end
