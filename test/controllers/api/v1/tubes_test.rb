require "test_helper"
require "api_test_helper"

class Api::V1::TubesTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    @remedy = remedies(:nux_vomica) # 12/80
    @alerts = alerts = []
    @send_message = TelegramNotifier.method(:send_message)
    TelegramNotifier.define_singleton_method(:send_message) { |**message| alerts << message }
  end

  teardown do
    TelegramNotifier.define_singleton_method(:send_message, @send_message)
  end

  test "a tube grows capacity and stock and leaves the shopping list" do
    @remedy.update!(restock_requested_at: Time.current, last_low_stock_alert_at: Time.current)
    add granules: 100, tubes: 2

    assert_response :created
    assert_equal [ 212, 280, false, false ],
      data["remedy"].values_at("remaining_granules", "total_granules", "restock_requested", "low_stock")
    assert_equal [ "restock", 12, 212, 200, "marco@test.com" ],
      data["adjustment"].values_at("type", "previous_granules", "new_granules", "delta", "user")
    assert_nil @remedy.reload.last_low_stock_alert_at
  end

  test "the capacity keeps only the old tubes that still hold something" do
    @remedy.update!(total_granules: 240)
    add granules: 80, tubes: 2
    assert_equal [ 172, 240 ], data["remedy"].values_at("remaining_granules", "total_granules")
  end

  test "granules default to the usual content of the brand" do
    BrandDefault.create!(brand: "Cemon Dynamis", tube_type: "granules", estimated_granules: 120)
    add
    assert_response :created
    assert_equal 120, data["adjustment"]["delta"]

    @remedy.update!(brands: nil)
    add tubes: 2
    assert_equal 160, data["adjustment"]["delta"]
  end

  test "a tube that leaves the remedy low sends no alert" do
    families(:rossi).update!(low_stock_threshold_percent: 60)
    add granules: 80 # 92 of 160
    assert_response :created
    assert data["remedy"]["low_stock"]
    assert_empty @alerts
  end

  test "at most 2000 granules in total" do
    add granules: 1000, tubes: 2
    assert_response :created
    assert_equal 2000, data["adjustment"]["delta"]

    assert_refused :granules, granules: 2001
    assert_refused :tubes, granules: 1000, tubes: 3
    assert_refused :tubes, tubes: 26
  end

  test "refuses unusable numbers" do
    [ 0, -5, "abc", 1.5 ].each do |value|
      assert_refused :granules, granules: value
      assert_refused :tubes, tubes: value
    end
  end

  test "another family's remedy is not found" do
    foreign = remedies(:bianchi_arnica)
    api :post, "/remedies/#{foreign.id}/tubes", params: { granules: 80 }
    assert_response :not_found
    assert_equal 80, foreign.reload.total_granules
  end

  private

  def add(**params)
    api :post, "/remedies/#{@remedy.id}/tubes", params: params
  end

  def assert_refused(field, **params)
    assert_no_difference("InventoryAdjustment.count", params.inspect) { add(**params) }
    assert_response :unprocessable_entity
    assert_equal [ field.to_s ], error["details"].keys
  end
end
