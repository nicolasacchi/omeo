require "test_helper"

# The custom Devise HTML views (app/views/devise/**) used to hardcode English
# copy, so sign-in / sign-up pages rendered English even under an Italian
# locale. All user-facing strings now resolve through I18n
# (config/locales/devise_views.{en,it}.yml). These end-to-end renders assert an
# unauthenticated visitor whose Accept-Language prefers Italian actually sees
# Italian, while the default English render is unchanged.
#
# (Locale resolution for guests is Accept-Language -> default; see
# ApplicationController#switch_locale and test/integration/locale_test.rb.)
class DeviseI18nTest < ActionDispatch::IntegrationTest
  IT_HEADER = { "Accept-Language" => "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7" }.freeze

  test "sign-in page renders Italian copy when Accept-Language prefers Italian" do
    get new_user_session_path, headers: IT_HEADER
    assert_response :success

    assert_includes @response.body, I18n.t("devise_views.sessions.new.subtitle", locale: :it)
    assert_includes @response.body, I18n.t("devise_views.sessions.new.submit", locale: :it)
    refute_includes @response.body, I18n.t("devise_views.sessions.new.subtitle", locale: :en)
  end

  test "sign-in page renders English copy by default" do
    get new_user_session_path
    assert_response :success

    assert_includes @response.body, I18n.t("devise_views.sessions.new.subtitle", locale: :en)
    refute_includes @response.body, I18n.t("devise_views.sessions.new.subtitle", locale: :it)
  end

  test "sign-up page renders Italian copy when Accept-Language prefers Italian" do
    open_invite
    get new_user_registration_path, headers: IT_HEADER
    assert_response :success

    assert_includes @response.body, I18n.t("devise_views.registrations.new.subtitle", locale: :it)
    assert_includes @response.body, I18n.t("devise_views.registrations.new.submit", locale: :it)
    refute_includes @response.body, I18n.t("devise_views.registrations.new.subtitle", locale: :en)
  end

  test "sign-up page renders English copy by default" do
    open_invite
    get new_user_registration_path
    assert_response :success

    assert_includes @response.body, I18n.t("devise_views.registrations.new.subtitle", locale: :en)
    refute_includes @response.body, I18n.t("devise_views.registrations.new.subtitle", locale: :it)
  end

  test "shared auth links localize to Italian" do
    # The sign-in page renders the shared links partial (Sign up / Forgot
    # password), the strings most likely to leak English from a partial.
    open_invite
    get new_user_session_path, headers: IT_HEADER
    assert_response :success

    assert_includes @response.body, I18n.t("devise_views.links.sign_up", locale: :it)
    assert_includes @response.body, I18n.t("devise_views.links.forgot_password", locale: :it)
  end

  private

  # Sign-up is by invitation.
  def open_invite
    invite = families(:rossi).family_invites.create!(email: "invitee@test.com", invited_by: users(:marco))
    get accept_family_invite_path(invite.token)
  end
end
