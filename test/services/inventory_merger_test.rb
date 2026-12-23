require "test_helper"

class InventoryMergerTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    Current.family = @family
    @merger = InventoryMerger.new(@family)
  end

  test "merges into existing remedy pool" do
    session = scan_sessions(:pending_scan)
    item = session.scan_items.create!(
      remedy_name: "Belladonna",
      potency: "30",
      scale: "CH",
      brand: "Boiron",
      confidence: 0.9,
      estimated_granules: 80
    )

    remedy_before = remedies(:belladonna)
    original_total = remedy_before.total_granules

    @merger.merge_scan_items([ item ])
    remedy_before.reload

    assert_equal original_total + 80, remedy_before.total_granules
  end

  test "creates new remedy when not found" do
    session = scan_sessions(:pending_scan)
    item = session.scan_items.create!(
      remedy_name: "Sulphur",
      potency: "200",
      scale: "CH",
      brand: "UNDA",
      confidence: 0.9,
      estimated_granules: 80
    )

    assert_difference "Remedy.count", 1 do
      @merger.merge_scan_items([ item ])
    end

    new_remedy = @family.remedies.find_by(name: "Sulphur", potency: "200", scale: "CH")
    assert_not_nil new_remedy
    assert_equal 80, new_remedy.total_granules
    assert_equal 80, new_remedy.remaining_granules
  end

  test "an item without a potency matches no remedy, least of all 30 CH" do
    item = scan_sessions(:pending_scan).scan_items.create!(remedy_name: "Belladonna")
    refute_includes ScanSession.inventory_keys(@family), InventoryMerger.key_for(item)
  end

  test "appends new brand to existing remedy" do
    session = scan_sessions(:pending_scan)
    item = session.scan_items.create!(
      remedy_name: "Belladonna",
      potency: "30",
      scale: "CH",
      brand: "UNDA",
      confidence: 0.9,
      estimated_granules: 80
    )

    @merger.merge_scan_items([ item ])
    remedies(:belladonna).reload

    assert_includes remedies(:belladonna).brands, "UNDA"
    assert_includes remedies(:belladonna).brands, "Boiron"
  end
end
