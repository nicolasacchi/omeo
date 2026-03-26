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

  test "type_label returns humanized adjustment type" do
    adj = InventoryAdjustment.new(adjustment_type: :lost_tube)
    assert_equal "Lost tube", adj.type_label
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
    %i[spillage lost_tube recount damage other].each do |type|
      adj = InventoryAdjustment.new(
        family: @family, remedy: @remedy, user: @user,
        adjustment_type: type, previous_granules: 65, new_granules: 50, delta: -15
      )
      assert adj.valid?, "#{type} should be valid"
    end
  end
end
