require "test_helper"

class PrescriptionsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
  end

  test "create deducts from inventory" do
    remedy = remedies(:belladonna)
    original = remedy.remaining_granules

    post prescriptions_url, params: {
      prescription: {
        remedy_id: remedy.id,
        granules_per_dose: 3,
        doses_per_day: 3,
        days: 3,
        reminders_enabled: false
      }
    }

    assert_response :redirect
    remedy.reload
    assert_equal original - 27, remedy.remaining_granules
  end

  test "create fails with insufficient stock" do
    remedy = remedies(:nux_vomica)  # only 12 remaining

    post prescriptions_url, params: {
      prescription: {
        remedy_id: remedy.id,
        granules_per_dose: 5,
        doses_per_day: 3,
        days: 3,
        reminders_enabled: false
      }
    }

    assert_response :unprocessable_entity
    remedy.reload
    assert_equal 12, remedy.remaining_granules  # unchanged
  end
end
