require "test_helper"
require "api_test_helper"

class Api::V1::DictionaryTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  test "the exact name comes first and is marked" do
    api :get, "/dictionary", params: { q: "sulphur" }

    assert_response :success
    assert_equal({ "name" => "Sulphur", "exact" => true }, data.first)
    assert_includes data, { "name" => "Sulphur Iodatum", "exact" => false }
  end

  test "suggests names for a beginning or a misspelling, ten at most" do
    api :get, "/dictionary", params: { q: "belladona" }
    assert_equal({ "name" => "Belladonna", "exact" => false }, data.first)

    api :get, "/dictionary", params: { q: "a" }
    assert_equal 10, data.size
  end

  test "an empty query suggests nothing" do
    [ {}, { q: " " } ].each do |params|
      api :get, "/dictionary", params: params
      assert_response :success
      assert_equal [], data
    end
  end
end
