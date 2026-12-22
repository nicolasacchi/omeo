require "test_helper"
require "api_test_helper"

class Api::V1::RestocksTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    @belladonna = remedies(:belladonna)
    @nux = remedies(:nux_vomica)
  end

  test "puts a remedy on the shopping list and takes it off" do
    api :put, "/remedies/#{@belladonna.id}/restock"
    assert_response :success
    assert_equal [ @belladonna.id, true ], data.values_at("id", "restock_requested")
    assert @belladonna.reload.restock_requested_at

    api :delete, "/remedies/#{@belladonna.id}/restock"
    assert_response :success
    assert_equal false, data["restock_requested"]
    assert_nil @belladonna.reload.restock_requested_at
  end

  test "requesting again keeps the first request" do
    @belladonna.update!(restock_requested_at: 2.days.ago)
    assert_no_changes(-> { @belladonna.reload.restock_requested_at }) { api :put, "/remedies/#{@belladonna.id}/restock" }
  end

  test "the shopping list says why and how much" do
    api :get, "/shopping-list"
    assert_equal({ @nux.id => [ "low_stock" ] }, reasons)

    [ @belladonna, @nux ].each { |remedy| remedy.update!(restock_requested_at: Time.current) }
    BrandDefault.create!(brand: "Cemon Dynamis", tube_type: "granules", estimated_granules: 120)
    api :get, "/shopping-list"

    assert_response :success
    assert_equal({ @belladonna.id => [ "requested" ], @nux.id => [ "low_stock", "requested" ] }, reasons)
    assert_equal [ 80, 120 ], data.map { |remedy| remedy["suggested_granules"] }
    assert_equal 2, response.parsed_body.dig("meta", "total")
  end

  test "another family's remedies are out of reach" do
    foreign = remedies(:bianchi_arnica)
    foreign.update!(restock_requested_at: 1.day.ago)

    api :get, "/shopping-list"
    assert_not_includes reasons.keys, foreign.id
    %i[put delete].each do |method|
      api method, "/remedies/#{foreign.id}/restock"
      assert_response :not_found
    end
    assert foreign.reload.restock_requested_at
  end

  private

  def reasons = data.to_h { |remedy| [ remedy["id"], remedy["reasons"] ] }
end
