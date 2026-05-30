require "test_helper"

class BrandDefaultTest < ActiveSupport::TestCase
  test "estimate_granules returns the brand+tube_type specific value" do
    assert_equal 80, BrandDefault.estimate_granules("Boiron", "granules")
    assert_equal 200, BrandDefault.estimate_granules("Boiron", "globuli")
  end

  test "estimate_granules defaults to granules when tube_type omitted" do
    assert_equal 80, BrandDefault.estimate_granules("Boiron")
  end

  test "globuli for an unknown brand falls back to the Default globuli (200), not granules (80)" do
    assert_equal 200, BrandDefault.estimate_granules("NoSuchBrand", "globuli")
  end

  test "unknown brand granules falls back to Default granules (80)" do
    assert_equal 80, BrandDefault.estimate_granules("NoSuchBrand", "granules")
  end
end
