require "test_helper"

class SetupControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "create makes a family for a user with no family" do
    user = User.create!(email: "newcomer@test.com", password: "password123")
    sign_in user

    assert_difference -> { Family.count }, 1 do
      post setup_url, params: { family_name: "Newcomer Family" }
    end

    assert_redirected_to root_path
    assert_equal "Newcomer Family", user.reload.family&.name
  end

  test "create is blocked for a user already in a family (no switch, no new family)" do
    sign_in users(:marco)
    original_family = users(:marco).family

    assert_no_difference -> { Family.count } do
      post setup_url, params: { family_name: "Hijack Family" }
    end

    assert_redirected_to root_path
    assert_equal original_family, users(:marco).reload.family
  end

  test "new redirects a user already in a family" do
    sign_in users(:marco)
    get setup_url
    assert_redirected_to root_path
  end
end
