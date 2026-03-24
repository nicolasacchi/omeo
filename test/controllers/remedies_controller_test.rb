require "test_helper"

class RemediesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "index shows only family remedies" do
    sign_in users(:marco)
    get remedies_url
    assert_response :success
    assert_match "Belladonna", response.body
    assert_no_match "Arnica Montana", response.body  # belongs to bianchi family
  end

  test "unauthenticated user redirected to sign in" do
    get remedies_url
    assert_response :redirect
  end

  test "user without family redirected to setup" do
    user = User.create!(email: "new@test.com", password: "password123")
    sign_in user
    get remedies_url
    assert_redirected_to setup_path
  end
end
