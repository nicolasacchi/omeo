require "test_helper"
require "api_test_helper"

class Api::V1::FamiliesTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  test "shows the token's family" do
    api(:get, "/family")
    assert_response :success
    assert_equal({ "id" => families(:rossi).id, "name" => "Rossi Family", "low_stock_threshold_percent" => 20 }, data)
  end

  test "changes only the fields it is given, in its own family" do
    api(:patch, "/family", params: { low_stock_threshold_percent: 35, id: families(:bianchi).id })
    assert_response :success
    assert_equal({ "id" => families(:rossi).id, "name" => "Rossi Family", "low_stock_threshold_percent" => 35 }, data)
    assert_equal 35, families(:rossi).reload.low_stock_threshold_percent
    assert_equal 25, families(:bianchi).reload.low_stock_threshold_percent
  end

  test "refuses invalid values without saving anything" do
    api(:patch, "/family", params: { name: "New name", low_stock_threshold_percent: 101 })
    assert_response :unprocessable_entity
    assert_equal "validation_failed", error["code"]
    assert_equal [ "low_stock_threshold_percent" ], error["details"].keys
    assert_equal "Rossi Family", families(:rossi).reload.name

    api(:patch, "/family", params: { name: nil })
    assert_response :unprocessable_entity
  end
end
