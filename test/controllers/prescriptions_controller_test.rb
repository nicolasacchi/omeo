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

  test "edit is blocked on a non-active prescription" do
    rx = prescriptions(:completed_nux)
    get edit_prescription_url(rx)
    assert_redirected_to prescription_url(rx)
  end

  test "update is blocked on a non-active prescription and changes no inventory" do
    rx = prescriptions(:completed_nux)
    remedy = rx.remedy
    original = remedy.remaining_granules

    patch prescription_url(rx), params: {
      prescription: { granules_per_dose: 9, doses_per_day: 3, days: 3, remedy_id: remedy.id, reminders_enabled: false }
    }

    assert_redirected_to prescription_url(rx)
    assert_equal original, remedy.reload.remaining_granules
    assert rx.reload.completed?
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

    # Change from 3x3x3=27 to 3x1x3=9 (delta -18, returns 18).
    # 65 + 18 = 83 would exceed the 80-granule tube capacity, so it caps at 80.
    patch prescription_url(rx), params: {
      prescription: { granules_per_dose: 3, doses_per_day: 1, days: 3, remedy_id: remedy.id, reminders_enabled: false }
    }

    assert_response :redirect
    remedy.reload
    assert_equal [ original + (27 - 9), remedy.total_granules ].min, remedy.remaining_granules
    assert_operator remedy.remaining_granules, :<=, remedy.total_granules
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
    # Old remedy gets 27 back (original total_deducted), capped at its 80-granule capacity.
    assert_equal [ 65 + 27, old_remedy.total_granules ].min, old_remedy.remaining_granules
    assert_operator old_remedy.remaining_granules, :<=, old_remedy.total_granules
    # New remedy loses 1
    assert_equal 12 - 1, new_remedy.remaining_granules
  end

  test "create rejects cross-family remedy_id and does not deduct" do
    foreign = remedies(:bianchi_arnica)
    original = foreign.remaining_granules

    post prescriptions_url, params: {
      prescription: {
        remedy_id: foreign.id,
        granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: false
      }
    }

    assert_response :not_found
    assert_equal original, foreign.reload.remaining_granules
    assert_equal 0, foreign.prescriptions.count
  end

  test "create rejects cross-family family_member_id" do
    remedy = remedies(:belladonna)
    original = remedy.remaining_granules

    post prescriptions_url, params: {
      prescription: {
        remedy_id: remedy.id,
        family_member_id: family_members(:luigi_member).id,
        granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: false
      }
    }

    assert_response :not_found
    assert_equal original, remedy.reload.remaining_granules
  end

  test "update rejects swapping to a cross-family remedy" do
    rx = prescriptions(:active_belladonna)
    foreign = remedies(:bianchi_arnica)
    original = foreign.remaining_granules

    patch prescription_url(rx), params: {
      prescription: { remedy_id: foreign.id, granules_per_dose: 1, doses_per_day: 1, days: 1, reminders_enabled: false }
    }

    assert_response :not_found
    assert_equal original, foreign.reload.remaining_granules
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
