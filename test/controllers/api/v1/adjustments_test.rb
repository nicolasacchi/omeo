require "test_helper"
require "api_test_helper"

class Api::V1::AdjustmentsTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    @remedy = remedies(:belladonna) # 65/80
    @alerts = alerts = []
    @send_message = TelegramNotifier.method(:send_message)
    TelegramNotifier.define_singleton_method(:send_message) { |**message| alerts << message }
  end

  teardown do
    TelegramNotifier.define_singleton_method(:send_message, @send_message)
  end

  test "lists adjustments newest first, also those of a deleted user" do
    @remedy.adjust_stock!(new_granules: 40, adjustment_type: "recount", user: users(:sofia))
    inventory_adjustments(:spillage_belladonna).update_columns(user_id: nil, created_at: 1.day.ago)
    api :get, "/remedies/#{@remedy.id}/adjustments"

    assert_response :success
    assert_equal [ [ "recount", "sofia@test.com" ], [ "spillage", nil ] ], data.map { |row| row.values_at("type", "user") }
    assert_equal [ 65, 50, -15, "Dropped the tube" ], data.last.values_at("previous_granules", "new_granules", "delta", "reason")
    assert_equal 2, response.parsed_body.dig("meta", "total")
  end

  test "each way of stating the change" do
    { { new_granules: 50 } => 50, { delta: -10 } => 40, { delta: 5 } => 45, { fraction_remaining: 0.5 } => 40,
      { new_granules: 80 } => 80, { fraction_remaining: 1 } => 80 }.each do |change, expected|
      adjust(**change)
      assert_response :created
      assert_equal expected, data["remedy"]["remaining_granules"], change.inspect
      assert_equal expected, @remedy.reload.remaining_granules
    end
  end

  test "a fraction describes the tube, which still holds what active courses booked" do
    @remedy.update!(remaining_granules: 80)
    Prescription.prescribe!(
      family: @remedy.family, user: users(:marco), remedy: @remedy, granules_per_dose: 3, doses_per_day: 3, days: 3
    )

    { { fraction_remaining: 1 } => 53, { fraction_remaining: 0.5 } => 13,
      { new_granules: 40 } => 40, { delta: -5 } => 35 }.each do |change, expected|
      adjust(**change)
      assert_response :created
      assert_equal [ expected, 27 ], data["remedy"].values_at("remaining_granules", "booked_granules"), change.inspect
    end

    # 20 granules are left and the course needs 27: a stock of 0 would hide that.
    adjust(fraction_remaining: 0.25)
    assert_response :unprocessable_entity
    assert_match "27 booked for running courses", error["details"]["fraction_remaining"].sole
    assert_equal 35, @remedy.reload.remaining_granules
  end

  test "answers with the audit entry" do
    adjust type: "spillage", delta: -10, reason: "Dropped it"

    adjustment = data["adjustment"]
    assert_equal [ "spillage", 65, 55, -10, "Dropped it", "marco@test.com", "test" ],
      adjustment.values_at("type", "previous_granules", "new_granules", "delta", "reason", "user", "via")
    assert_equal @remedy, InventoryAdjustment.find(adjustment["id"]).remedy
  end

  test "exactly one way of stating the change is required" do
    [ {}, { delta: nil }, { delta: 1, new_granules: 3 }, { new_granules: 40, fraction_remaining: 0.5 } ].each do |change|
      assert_refused :new_granules, **change
    end
    adjust delta: -5, new_granules: nil
    assert_response :created
  end

  test "a change that would leave the range is refused, not clamped" do
    assert_refused :delta, delta: -66
    assert_refused :delta, delta: 16
    assert_refused :new_granules, new_granules: 81
    assert_refused :new_granules, new_granules: -1
  end

  test "refuses unusable values" do
    assert_refused :new_granules, new_granules: "abc"
    assert_refused :delta, delta: 1.5
    assert_refused :fraction_remaining, fraction_remaining: 1.1
    assert_refused :fraction_remaining, fraction_remaining: -0.1
    assert_refused :fraction_remaining, fraction_remaining: "half"
    assert_refused :reason, delta: -1, reason: "x" * 501
  end

  test "only the types a person can pick are accepted" do
    [ "restock", "prescription_cancelled", "finished", "theft", nil, 0 ].each { |type| assert_refused :type, type: type, delta: -1 }

    api :post, "/remedies/#{@remedy.id}/adjustments", params: { delta: -1 }
    assert_response :bad_request
    assert_equal "parameter_missing", error["code"]
  end

  test "alerts the family when the stock gets low" do
    adjust new_granules: 40
    assert_empty @alerts

    adjust new_granules: 5
    assert_equal [ "12345" ], @alerts.map { |alert| alert[:chat_id] }
    assert data["remedy"]["low_stock"]
  end

  test "another family's remedy is not found" do
    foreign = remedies(:bianchi_arnica)
    api :get, "/remedies/#{foreign.id}/adjustments"
    assert_response :not_found
    api :post, "/remedies/#{foreign.id}/adjustments", params: { type: "recount", new_granules: 1 }
    assert_response :not_found
    assert_equal 80, foreign.reload.remaining_granules
  end

  private

  def adjust(type: "recount", **params)
    api :post, "/remedies/#{@remedy.id}/adjustments", params: { type: type, **params }
  end

  def assert_refused(field, **params)
    assert_no_difference("InventoryAdjustment.count", params.inspect) { adjust(**params) }
    assert_response :unprocessable_entity
    assert_equal [ field.to_s ], error["details"].keys
    assert_equal 65, @remedy.reload.remaining_granules
  end
end
