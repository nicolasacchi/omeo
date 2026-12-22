require "test_helper"

class InventoryAdjustmentTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    @remedy = remedies(:belladonna)
    @user = users(:marco)
  end

  test "valid adjustment saves successfully" do
    adj = InventoryAdjustment.new(
      family: @family, remedy: @remedy, user: @user,
      adjustment_type: :spillage, previous_granules: 65, new_granules: 50, delta: -15
    )
    assert adj.valid?
  end

  test "rejects negative new_granules" do
    adj = InventoryAdjustment.new(
      family: @family, remedy: @remedy, user: @user,
      adjustment_type: :spillage, previous_granules: 65, new_granules: -5, delta: -70
    )
    refute adj.valid?
  end

  test "type_label follows the current locale" do
    adj = InventoryAdjustment.new(adjustment_type: :lost_tube)
    assert_equal "Lost tube", adj.type_label
    I18n.with_locale(:it) { assert_equal "Tubo perso", adj.type_label }
  end

  test "every adjustment type has a label" do
    InventoryAdjustment.adjustment_types.each_key do |type|
      I18n.available_locales.each do |locale|
        assert I18n.exists?("inventory_adjustments.types.#{type}", locale, fallback: false), "#{type} has no #{locale} label"
      end
    end
  end

  test "recent scope returns ordered by newest first" do
    old = @remedy.inventory_adjustments.create!(
      family: @family, user: @user, adjustment_type: :recount,
      previous_granules: 60, new_granules: 65, delta: 5, created_at: 2.days.ago
    )
    newest = @remedy.inventory_adjustments.create!(
      family: @family, user: @user, adjustment_type: :spillage,
      previous_granules: 65, new_granules: 50, delta: -15, created_at: 1.second.from_now
    )
    results = @remedy.inventory_adjustments.recent
    assert_equal newest, results.first
  end

  test "all adjustment types are valid" do
    # Iterate the enum itself so any future type (e.g. prescription_cancelled) is
    # covered automatically rather than drifting out of this list.
    InventoryAdjustment.adjustment_types.keys.each do |type|
      adj = InventoryAdjustment.new(
        family: @family, remedy: @remedy, user: @user,
        adjustment_type: type, previous_granules: 65, new_granules: 50, delta: -15
      )
      assert adj.valid?, "#{type} should be valid"
    end
  end

  test "signed_delta prefixes non-negative deltas with +" do
    assert_equal "+5", InventoryAdjustment.new(delta: 5).signed_delta
    assert_equal "+0", InventoryAdjustment.new(delta: 0).signed_delta
    assert_equal "-15", InventoryAdjustment.new(delta: -15).signed_delta
  end
end
