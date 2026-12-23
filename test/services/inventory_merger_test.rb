require "test_helper"

class InventoryMergerTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    Current.family = @family
    @merger = InventoryMerger.new(@family, user: users(:sofia))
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

  test "a scanned tube of a known remedy is logged and takes it off the shopping list" do
    remedy = remedies(:nux_vomica) # 12/80
    remedy.update!(restock_requested_at: Time.current)

    merge tube("Nux Vomica", "200", "K")

    remedy.reload
    assert_equal [ 92, 160, nil ], remedy.values_at(:remaining_granules, :total_granules, :restock_requested_at)
    adjustment = remedy.inventory_adjustments.sole
    assert_equal [ "restock", 12, 92, users(:sofia) ],
      [ adjustment.adjustment_type, adjustment.previous_granules, adjustment.new_granules, adjustment.user ]
  end

  test "a scan whose author is gone still leaves an audit row" do
    remedy = remedies(:nux_vomica)
    InventoryMerger.new(@family, user: nil).merge_scan_items([ tube("Nux Vomica", "200", "K") ])

    assert_equal 92, remedy.reload.remaining_granules
    assert_equal [ "restock", nil, 80 ], remedy.inventory_adjustments.sole.values_at(:adjustment_type, :user_id, :delta)
  end

  test "several tubes of one remedy in one scan add up, one entry each with the final stock" do
    merged = merge(
      tube("Nux Vomica", "200", "K"), tube("Sulphur", "30", "CH"), tube("Nux Vomica", "200", "K"), tube("Sulphur", "30", "CH")
    )

    nux = [ "Nux Vomica 200K", 172, 240 ]
    sulphur = [ "Sulphur 30CH", 160, 160 ]
    assert_equal [ nux, sulphur, nux, sulphur ],
      merged.map { |remedy| [ remedy.display_name, remedy.remaining_granules, remedy.total_granules ] }
    assert_equal [ 172, 240 ], remedies(:nux_vomica).reload.values_at(:remaining_granules, :total_granules)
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

  private

  def merge(*items) = @merger.merge_scan_items(items)

  def tube(name, potency, scale)
    scan_sessions(:pending_scan).scan_items.create!(remedy_name: name, potency: potency, scale: scale, estimated_granules: 80)
  end
end
