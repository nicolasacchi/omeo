require "test_helper"

class UsersRegistrationsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  SIGN_UP = { email: "stranger@test.com", password: "password123", password_confirmation: "password123" }.freeze

  test "a visitor without an invite cannot sign up" do
    get new_user_registration_path
    assert_redirected_to new_user_session_path
    assert_equal I18n.t("account.registrations.invite_only"), flash[:alert]

    assert_no_difference -> { User.count } do
      post user_registration_path, params: { user: SIGN_UP }
    end
    assert_redirected_to new_user_session_path

    get root_path
    assert_select "a[href=?]", new_user_registration_path, count: 0
    get new_user_session_path
    assert_select "a[href=?]", new_user_registration_path, count: 0
  end

  test "an invite opens an account for the invited address only, which can then join" do
    invite = families(:rossi).family_invites.create!(email: "invitee@test.com", invited_by: users(:marco))
    get accept_family_invite_path(invite.token)
    get new_user_registration_path
    assert_select "input[name='user[email]'][readonly][value=?]", "invitee@test.com"

    post user_registration_path, params: { user: SIGN_UP }
    assert_redirected_to accept_family_invite_path(invite.token)
    assert_not User.exists?(email: "stranger@test.com")

    post do_accept_family_invite_path(invite.token)
    assert_equal families(:rossi), User.find_by!(email: "invitee@test.com").family
  end

  test "an invite that expired or was cancelled no longer opens an account" do
    invite = families(:rossi).family_invites.create!(email: "invitee@test.com", invited_by: users(:marco))
    get accept_family_invite_path(invite.token)

    invite.update_columns(expires_at: 1.minute.ago)
    assert_no_difference(-> { User.count }) { post user_registration_path, params: { user: SIGN_UP } }

    invite.destroy!
    assert_no_difference(-> { User.count }) { post user_registration_path, params: { user: SIGN_UP } }
  end

  test "the first account of a new installation needs no invite" do
    User.destroy_all

    get new_user_registration_path
    assert_response :success
    post user_registration_path, params: { user: SIGN_UP }
    assert User.exists?(email: "stranger@test.com")

    delete destroy_user_session_path
    assert_no_difference -> { User.count } do
      post user_registration_path, params: { user: SIGN_UP.merge(email: "second@test.com") }
    end
  end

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

  test "deleting your account leaves the family its doses, scans, photos and tubes to identify" do
    marco = users(:marco)
    dose = prescriptions(:active_belladonna).dose_events.create!(family: families(:rossi), user: marco, status: :taken, source: :web)
    scan = families(:rossi).scan_sessions.create!(user: marco, status: :pending_review)
    scan.image.attach(io: StringIO.new("photo"), filename: "tray.jpg", content_type: "image/jpeg")
    unclear = scan.scan_items.create!(remedy_name: "Natr", unclear: true)
    marco.telegram_conversations.create!(chat_id: "1", flow: "scan_correction", scan_session: scan, expires_at: 1.hour.from_now)

    sign_in marco
    delete user_registration_path

    assert_redirected_to root_path
    assert_not User.exists?(marco.id)
    assert_nil dose.reload.user_id
    assert_nil scan.reload.user_id
    assert scan.image.attached?
    assert_includes ScanItem.to_identify(families(:rossi)), unclear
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

  test "a stranger's wrong passwords do not sign the owner out" do
    marco = users(:marco)
    post user_session_path, params: { user: { email: marco.email, password: "password123", remember_me: "1" } }

    stranger = open_session
    10.times { stranger.post user_session_path, params: { user: { email: marco.email, password: "wrong-password" } } }
    assert marco.reload.access_locked?

    get remedies_path
    assert_response :success

    # A phone that restarted the browser has only the "remember me" cookie left.
    cookies.delete("_remedium_session")
    get remedies_path
    assert_response :success

    assert marco.reload.access_locked?
    stranger.post user_session_path, params: { user: { email: marco.email, password: "password123" } }
    stranger.get remedies_path
    stranger.assert_redirected_to new_user_session_path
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
