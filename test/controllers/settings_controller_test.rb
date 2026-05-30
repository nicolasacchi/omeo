require "test_helper"

class SettingsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup { sign_in users(:marco) }

  test "show renders the family settings" do
    get settings_url
    assert_response :success
  end

  test "update changes the low-stock threshold" do
    patch settings_url, params: { family: { low_stock_threshold_percent: 35 } }
    assert_redirected_to settings_path
    assert_equal 35, families(:rossi).reload.low_stock_threshold_percent
  end

  test "generate_telegram_token sets a link token on the current user" do
    assert_nil users(:marco).telegram_link_token
    post generate_telegram_token_settings_url
    assert_redirected_to settings_path
    assert users(:marco).reload.telegram_link_token.present?
  end
end
