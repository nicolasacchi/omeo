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

  test "one dilution written in several ways is one remedy" do
    nux = remedies(:nux_vomica)
    [ [ "1M", "K" ], [ "1mk", "K" ], [ "MK", "K" ], [ " mk ", "" ] ].each do |potency, scale|
      nux.update!(potency: "200", scale: "K")
      nux.update!(potency: potency, scale: scale)
      assert_equal %w[MK K], nux.reload.values_at(:potency, :scale), [ potency, scale ].inspect
      assert_equal [ nux ], nux.family.remedies.with_dilution(potency, scale).to_a, [ potency, scale ].inspect
    end

    again = nux.family.remedies.build(name: nux.name, potency: "1M", scale: "K", total_granules: 80, remaining_granules: 80)
    refute again.valid?
    assert again.errors.of_kind?(:name, :taken)
  end

  test "different dilutions stay different remedies" do
    [ %w[1M CH], %w[1000 K], %w[200 CH], %w[6 LM] ].each do |potency, scale|
      remedy = families(:rossi).remedies.create!(name: "Sulphur", potency: potency, scale: scale, total_granules: 80, remaining_granules: 80)
      assert_equal [ potency, scale ], remedy.reload.values_at(:potency, :scale)
    end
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

  test "remaining_granules cannot exceed total_granules" do
    remedy = remedies(:belladonna) # 65/80
    remedy.remaining_granules = 100
    refute remedy.valid?
    assert remedy.errors[:remaining_granules].any?
  end

  test "low_stock? agrees with the SQL scope near the threshold (unrounded ratio)" do
    # 1996/10000 = 19.96%, which rounds to 20.0%. The predicate must NOT use the
    # rounded fill_percentage, or it would disagree with the low_stock scope.
    remedy = families(:rossi).remedies.create!(
      name: "Edgecase", potency: "30", scale: "CH", total_granules: 10_000, remaining_granules: 1_996
    )
    assert remedy.low_stock?(20), "19.96% must read as low (matches the SQL scope)"
    assert_includes families(:rossi).remedies.low_stock(20).to_a, remedy
  end

  test "low_stock? is false for a zero-capacity remedy (matches the scope)" do
    remedy = Remedy.new(total_granules: 0, remaining_granules: 0)
    refute remedy.low_stock?(20)
  end

  test "location is squished and blank becomes nil" do
    remedy = remedies(:belladonna)
    remedy.update!(location: "  Kitchen   drawer ")
    assert_equal "Kitchen drawer", remedy.reload.location
    remedy.update!(location: "  ")
    assert_nil remedy.reload.location
  end

  test "location is limited to 80 characters" do
    remedy = remedies(:belladonna)
    assert remedy.update(location: "a" * 80)
    refute remedy.update(location: "a" * 81)
  end

  test "to_restock is low or requested remedies, within the family" do
    remedies(:bianchi_arnica).update!(restock_requested_at: Time.current)
    rossi = families(:rossi).remedies
    assert_equal [ remedies(:nux_vomica) ], rossi.to_restock(20).to_a

    remedies(:belladonna).update!(restock_requested_at: Time.current)
    assert_equal [ remedies(:belladonna), remedies(:nux_vomica) ], rossi.to_restock(20).order(:name).to_a
  end

  test "expiring_within includes the last day and already expired remedies" do
    remedy = remedies(:belladonna)
    { 1.day.ago => true, 60.days.from_now => true, 61.days.from_now => false }.each do |time, expected|
      remedy.update!(expires_on: time.to_date)
      assert_equal expected, families(:rossi).remedies.expiring_within(60.days).include?(remedy), "expires #{time.to_date}"
    end
  end

  test "a remedy is still good on its expiry date" do
    assert Remedy.new(expires_on: Date.yesterday).expired?
    refute Remedy.new(expires_on: Date.current).expired?
    refute Remedy.new(expires_on: nil).expired?
  end

  test "add_tube! grows stock and capacity and logs who restocked" do
    remedy = remedies(:nux_vomica) # 12/80
    remedy.update!(restock_requested_at: Time.current)

    adjustment = remedy.add_tube!(granules: 80, user: users(:sofia))

    remedy.reload
    assert_equal [ 92, 160 ], [ remedy.remaining_granules, remedy.total_granules ]
    assert_nil remedy.restock_requested_at
    assert adjustment.restock?
    assert_equal [ 12, 92, 80 ], [ adjustment.previous_granules, adjustment.new_granules, adjustment.delta ]
    assert_equal users(:sofia), adjustment.user
  end

  test "by_fill orders ascending by fill ratio in SQL" do
    ordered = families(:rossi).remedies.by_fill.to_a
    # nux_vomica 12/80 = 15% is the lowest-filled rossi remedy.
    assert_equal "Nux Vomica", ordered.first.name
    assert_operator ordered.first.fill_percentage, :<=, ordered.last.fill_percentage
  end

  test "search matches every word against name, potency and scale in any order" do
    family = families(:rossi)
    assert_equal [ remedies(:belladonna) ], family.remedies.search("30ch bella").to_a
    assert_empty family.remedies.search("belladonna 200")
    assert_empty family.remedies.search("%")
  end
end
