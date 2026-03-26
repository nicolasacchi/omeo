require "test_helper"

class InventoryAdjustmentsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
    @remedy = remedies(:belladonna)
  end

  test "create adjusts remedy stock downward" do
    post remedy_adjustments_url(@remedy), params: {
      inventory_adjustment: { new_granules: 40, adjustment_type: "spillage", reason: "dropped it" }
    }
    assert_response :redirect
    @remedy.reload
    assert_equal 40, @remedy.remaining_granules
  end

  test "create adjusts remedy stock upward on recount" do
    post remedy_adjustments_url(@remedy), params: {
      inventory_adjustment: { new_granules: 75, adjustment_type: "recount", reason: "found extra" }
    }
    assert_response :redirect
    @remedy.reload
    assert_equal 75, @remedy.remaining_granules
  end

  test "create records correct delta and previous values" do
    post remedy_adjustments_url(@remedy), params: {
      inventory_adjustment: { new_granules: 30, adjustment_type: "lost_tube" }
    }
    adj = InventoryAdjustment.last
    assert_equal 65, adj.previous_granules
    assert_equal 30, adj.new_granules
    assert_equal(-35, adj.delta)
    assert_equal "lost_tube", adj.adjustment_type
  end

  test "tenant isolation prevents adjusting other family remedy" do
    other_remedy = remedies(:bianchi_arnica)
    post remedy_adjustments_url(other_remedy), params: {
      inventory_adjustment: { new_granules: 10, adjustment_type: "spillage" }
    }
    assert_response :not_found
  end
end
