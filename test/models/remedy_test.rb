require "test_helper"

class RemedyTest < ActiveSupport::TestCase
  test "fill_percentage calculates correctly" do
    remedy = remedies(:belladonna)
    assert_equal 81.3, remedy.fill_percentage
  end

  test "fill_percentage returns 0 when total is zero" do
    remedy = Remedy.new(total_granules: 0, remaining_granules: 0)
    assert_equal 0, remedy.fill_percentage
  end

  test "fill_status returns green when above 50%" do
    assert_equal :green, remedies(:belladonna).fill_status
  end

  test "fill_status returns red when below 20%" do
    assert_equal :red, remedies(:nux_vomica).fill_status
  end

  test "low_stock? detects low stock remedies" do
    assert remedies(:nux_vomica).low_stock?(20)
    refute remedies(:belladonna).low_stock?(20)
  end

  test "display_name formats correctly" do
    assert_equal "Belladonna 30CH", remedies(:belladonna).display_name
  end

  test "brands_list splits comma-separated brands" do
    remedy = Remedy.new(brands: "Boiron, Cemon Dynamis")
    assert_equal [ "Boiron", "Cemon Dynamis" ], remedy.brands_list
  end

  test "add_brand does not duplicate" do
    remedy = remedies(:belladonna)
    remedy.add_brand("Boiron")
    assert_equal [ "Boiron" ], remedy.brands_list
  end

  test "add_brand appends new brand" do
    remedy = remedies(:belladonna)
    remedy.add_brand("UNDA")
    assert_includes remedy.brands_list, "UNDA"
    assert_includes remedy.brands_list, "Boiron"
  end

  test "unique index prevents duplicate remedy in same family" do
    assert_raises(ActiveRecord::RecordInvalid) do
      Remedy.create!(
        family: families(:rossi),
        name: "Belladonna",
        potency: "30",
        scale: "CH"
      )
    end
  end

  test "by_fill orders ascending by fill ratio in SQL" do
    ordered = families(:rossi).remedies.by_fill.to_a
    # nux_vomica 12/80 = 15% is the lowest-filled rossi remedy.
    assert_equal "Nux Vomica", ordered.first.name
    assert_operator ordered.first.fill_percentage, :<=, ordered.last.fill_percentage
  end
end
