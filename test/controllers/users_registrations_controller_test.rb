require "test_helper"

class UsersRegistrationsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  # C1: self-deleting must nullify, not destroy, prescriptions/reminders
  # created for other family members (or for yourself) -- only the User row
  # and the flash copy change here; app/models/user.rb owns the nullify
  # semantics, this just confirms they hold end-to-end through the real
  # DELETE /users request.
  test "deleting your account nullifies your prescriptions and preserves their reminders" do
    marco = users(:marco)
    prescription = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: marco,
      family_member: family_members(:sofia_member),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    reminder = prescription.reminders.create!(scheduled_at: 1.hour.from_now, channel: :telegram)

    sign_in marco
    delete user_registration_path

    assert_redirected_to root_path
    assert_equal I18n.t("account.registrations.destroyed"), flash[:notice]

    assert_not User.exists?(marco.id)
    assert Prescription.exists?(prescription.id)
    assert_nil prescription.reload.user_id
    assert Reminder.exists?(reminder.id)
  end

  test "deleting your account does not touch other family members' own data" do
    marco_id = users(:marco).id
    sofia_id = users(:sofia).id
    sign_in users(:marco)

    assert_difference -> { User.count }, -1 do
      delete user_registration_path
    end

    assert_not User.exists?(marco_id)
    assert User.exists?(sofia_id), "other family members must be unaffected"
  end

  # S5: Devise :lockable, config.maximum_attempts = 10 (config/initializers/devise.rb)
  test "locks the account after 10 failed sign-in attempts and blocks further sign-in" do
    marco = users(:marco)
    refute marco.access_locked?

    10.times do
      post user_session_path, params: { user: { email: marco.email, password: "wrong-password" } }
    end

    assert marco.reload.access_locked?

    # Even the correct password must not authenticate a locked account.
    post user_session_path, params: { user: { email: marco.email, password: "password123" } }
    get remedies_path
    assert_redirected_to new_user_session_path
  end

  test "does not lock the account before the maximum attempts is reached" do
    marco = users(:marco)

    9.times do
      post user_session_path, params: { user: { email: marco.email, password: "wrong-password" } }
    end
    refute marco.reload.access_locked?

    post user_session_path, params: { user: { email: marco.email, password: "password123" } }
    get remedies_path
    assert_response :success, "the 10th attempt was the correct password, so it must sign in"
  end
end
