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

  test "edit renders form" do
    rx = prescriptions(:active_belladonna)
    get edit_prescription_url(rx)
    assert_response :success
  end

  test "update with same remedy applies inventory delta" do
    rx = prescriptions(:active_belladonna)
    remedy = rx.remedy
    original = remedy.remaining_granules # 65

    # Change from 3x3x3=27 to 3x3x5=45 (delta +18)
    patch prescription_url(rx), params: {
      prescription: { granules_per_dose: 3, doses_per_day: 3, days: 5, remedy_id: remedy.id, reminders_enabled: false }
    }

    assert_response :redirect
    remedy.reload
    assert_equal original - (45 - 27), remedy.remaining_granules
  end

  test "update with decreased doses returns granules" do
    rx = prescriptions(:active_belladonna)
    remedy = rx.remedy
    original = remedy.remaining_granules # 65

    # Change from 3x3x3=27 to 3x1x3=9 (delta -18, returns 18)
    patch prescription_url(rx), params: {
      prescription: { granules_per_dose: 3, doses_per_day: 1, days: 3, remedy_id: remedy.id, reminders_enabled: false }
    }

    assert_response :redirect
    remedy.reload
    assert_equal original + (27 - 9), remedy.remaining_granules
  end

  test "update with different remedy swaps inventory" do
    rx = prescriptions(:active_belladonna)
    old_remedy = rx.remedy # belladonna, 65 remaining
    new_remedy = remedies(:nux_vomica) # 12 remaining

    # Change remedy, new prescription: 1x1x1=1 (small enough for nux_vomica stock)
    patch prescription_url(rx), params: {
      prescription: { remedy_id: new_remedy.id, granules_per_dose: 1, doses_per_day: 1, days: 1, reminders_enabled: false }
    }

    assert_response :redirect
    old_remedy.reload
    new_remedy.reload
    # Old remedy gets 27 back (original total_deducted)
    assert_equal 65 + 27, old_remedy.remaining_granules
    # New remedy loses 1
    assert_equal 12 - 1, new_remedy.remaining_granules
  end

  test "duplicate renders new form with pre-filled values" do
    rx = prescriptions(:active_belladonna)
    get duplicate_prescription_url(rx)
    assert_response :success
  end

  test "cancel transitions prescription to cancelled" do
    rx = prescriptions(:active_belladonna)
    patch cancel_prescription_url(rx)
    assert_response :redirect
    rx.reload
    assert_equal "cancelled", rx.status
  end
end
