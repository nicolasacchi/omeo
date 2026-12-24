require "test_helper"

# With config.i18n.raise_on_missing_translations = true (test env), rendering any
# view that references a missing i18n key raises. This smoke test GETs every
# user-facing page so a missing/typo'd key fails the build instead of shipping a
# "translation missing" string to production.
class I18nRenderSmokeTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "guest home page renders" do
    get root_path
    assert_response :success
  end

  test "all authenticated pages render without missing translations" do
    sign_in users(:marco)
    remedy = remedies(:belladonna)
    rx = prescriptions(:active_belladonna)

    [
      root_path,
      remedies_path,
      remedy_path(remedy),
      edit_remedy_path(remedy),
      new_remedy_adjustment_path(remedy),
      prescriptions_path,
      new_prescription_path,
      prescription_path(rx),
      edit_prescription_path(rx),
      duplicate_prescription_path(rx),
      new_scan_session_path,
      scan_session_path(scan_sessions(:pending_scan)),
      settings_path,
      edit_user_registration_path
    ].each do |path|
      get path
      assert_response :success, "expected 200 rendering #{path}"
    end
  end

  test "scan pages render in every status and language" do
    scan = scan_sessions(:pending_scan)
    unread = families(:rossi).scan_sessions.create!(user: users(:marco), status: :pending_review)
    unread.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
    scan.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH", estimated_granules: 80)
    scan.scan_items.create!(remedy_name: "?", unclear: true)
    sign_in users(:marco)

    I18n.available_locales.each do |locale|
      users(:marco).update!(locale: locale)
      ScanSession.statuses.each_key do |status|
        scan.update_column(:status, status)
        [ dashboard_path, activity_path, scan_sessions_path, scan_session_path(scan), scan_session_path(unread) ].each do |path|
          get path
          assert_response :success, "#{path} (#{status}, #{locale})"
        end
      end
    end
  end

  test "setup form renders for a user without a family" do
    sign_in User.create!(email: "nofamily@test.com", password: "password123")
    get setup_url
    assert_response :success
  end

  test "family invite — invited branch renders (matching email, no family)" do
    invite = families(:rossi).family_invites.create!(email: "joiner@test.com", invited_by: users(:marco))
    sign_in User.create!(email: "joiner@test.com", password: "password123")
    get accept_family_invite_path(invite.token)
    assert_response :success
  end

  test "family invite — email-mismatch branch renders" do
    invite = families(:rossi).family_invites.create!(email: "someone@test.com", invited_by: users(:marco))
    sign_in User.create!(email: "different@test.com", password: "password123")
    get accept_family_invite_path(invite.token)
    assert_response :success
  end

  test "family invite — already-in-family branch renders" do
    invite = families(:bianchi).family_invites.create!(email: users(:marco).email, invited_by: users(:luigi))
    sign_in users(:marco)
    get accept_family_invite_path(invite.token)
    assert_response :success
  end

  test "family invite — invalid token renders the not-found page" do
    sign_in users(:marco)
    get accept_family_invite_path("no-such-token")
    assert_response :not_found
  end
end
