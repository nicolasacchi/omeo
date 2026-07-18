require "test_helper"

# Per-user locale switching (review P1: web is English-only but fully
# i18n-keyed; the bot already understands Italian). Locale resolution order
# is: signed-in user.locale -> Accept-Language header -> config.i18n.default_locale
# (see ApplicationController#switch_locale). The whole suite otherwise runs in
# :en (test_helper does not touch I18n.locale), so these are the only tests
# that exercise :it rendering end-to-end.
class LocaleTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "guest gets the default (English) locale with no Accept-Language header" do
    get root_path
    assert_response :success
    assert_select "p", text: I18n.t("pages.home.tagline", locale: :en)
  end

  test "guest gets Italian when Accept-Language prefers it" do
    get root_path, headers: { "Accept-Language" => "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7" }
    assert_response :success
    assert_select "p", text: I18n.t("pages.home.tagline", locale: :it)
  end

  test "guest falls back to default when Accept-Language has no supported locale" do
    get root_path, headers: { "Accept-Language" => "fr-FR,fr;q=0.9,de;q=0.8" }
    assert_response :success
    assert_select "p", text: I18n.t("pages.home.tagline", locale: :en)
  end

  test "signed-in user with locale it sees Italian nav and settings copy, overriding Accept-Language" do
    user = users(:marco)
    user.update!(locale: "it")
    sign_in user

    get dashboard_url, headers: { "Accept-Language" => "en-US,en;q=0.9" }
    assert_response :success
    assert_select "a", text: I18n.t("nav.dashboard", locale: :it)

    get settings_url
    assert_response :success
    assert_select "h2", text: I18n.t("settings.show.family_section", locale: :it)
    assert_select "label", text: I18n.t("settings.show.language_label", locale: :it)
  end

  test "locale resets between requests (I18n.locale is not leaked across threads)" do
    italian_user = users(:marco)
    italian_user.update!(locale: "it")
    sign_in italian_user
    get dashboard_url
    assert_select "a", text: I18n.t("nav.dashboard", locale: :it)

    sign_out italian_user
    sign_in users(:luigi) # locale defaults to "en"
    get dashboard_url
    assert_select "a", text: I18n.t("nav.dashboard", locale: :en)
  end

  test "switching the language setting changes subsequent renders" do
    user = users(:marco)
    sign_in user
    assert_equal "en", user.locale

    patch settings_url, params: {
      family: { name: families(:rossi).name, low_stock_threshold_percent: families(:rossi).low_stock_threshold_percent },
      user: { locale: "it" }
    }
    assert_redirected_to settings_path
    assert_equal "it", user.reload.locale

    get settings_url
    assert_response :success
    assert_select "h2", text: I18n.t("settings.show.family_section", locale: :it)
  end

  test "an invalid locale value is rejected and does not change the user or family" do
    user = users(:marco)
    sign_in user
    family = families(:rossi)
    original_threshold = family.low_stock_threshold_percent

    patch settings_url, params: {
      family: { name: family.name, low_stock_threshold_percent: 99 },
      user: { locale: "fr" }
    }
    assert_response :unprocessable_entity
    assert_equal "en", user.reload.locale
    assert_equal original_threshold, family.reload.low_stock_threshold_percent
  end
end
