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

  test "a stock level that is not a whole number within the capacity is refused, the rest stays as typed" do
    [ "", "abc", "-5", "12.5", "81" ].each do |level|
      assert_no_difference -> { InventoryAdjustment.count } do
        post remedy_adjustments_url(@remedy), params: {
          inventory_adjustment: { new_granules: level, adjustment_type: "damage", reason: "got wet" }
        }
      end

      assert_response :unprocessable_entity, "for #{level.inspect}"
      assert_equal 65, @remedy.reload.remaining_granules
      assert_select "#new_granules_error", text: "Enter a whole number from 0 to 80."
      assert_select "option[selected][value=damage]"
      assert_select "input[name='inventory_adjustment[reason]'][value='got wet']"
    end
  end

  test "a stock level of 0 is accepted" do
    post remedy_adjustments_url(@remedy), params: {
      inventory_adjustment: { new_granules: "0", adjustment_type: "lost_tube" }
    }
    assert_redirected_to remedy_path(@remedy)
    assert_equal 0, @remedy.reload.remaining_granules
  end

  test "the form tells who counted the tube how many granules are set aside for courses" do
    get new_remedy_adjustment_url(@remedy) # its course is used up
    assert_select "#adjustment_booked", count: 0

    prescriptions(:active_belladonna).update!(started_at: Time.current)
    get new_remedy_adjustment_url(@remedy)
    assert_select "#adjustment_booked", text: /subtract 27 granules/
  end

  test "tenant isolation prevents adjusting other family remedy" do
    other_remedy = remedies(:bianchi_arnica)
    post remedy_adjustments_url(other_remedy), params: {
      inventory_adjustment: { new_granules: 10, adjustment_type: "spillage" }
    }
    assert_response :not_found
  end
end
