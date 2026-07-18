require "test_helper"

class DashboardControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "unauthenticated user redirected to sign in" do
    get dashboard_url
    assert_response :redirect
  end

  test "user without family redirected to setup" do
    user = User.create!(email: "new@test.com", password: "password123")
    sign_in user
    get dashboard_url
    assert_redirected_to setup_path
  end

  test "index renders 200 and shows the family snapshot" do
    sign_in users(:marco)
    reminder = prescriptions(:active_belladonna).reminders.create!(
      scheduled_at: Time.current.change(hour: 9, min: 0), channel: :telegram
    )

    get dashboard_url
    assert_response :success

    # All three stat tiles (active courses, low stock, doses due today) read
    # "1": active_belladonna is the only :active prescription for rossi,
    # nux_vomica is the only remedy below rossi's 20% threshold, and exactly
    # one reminder was scheduled for today above.
    assert_select "p.text-2xl", text: "1", count: 3
    # nux_vomica is 12/80 (15%), below rossi's 20% threshold -> low stock.
    assert_match "Nux Vomica", response.body
    assert_no_match "Arnica Montana", response.body # belongs to bianchi family

    # today's reminder shows the remedy + member + time
    assert_match "Belladonna", response.body
    assert_match reminder.scheduled_at.strftime("%H:%M"), response.body
  end

  test "authenticated root renders the dashboard, not the inventory grid" do
    sign_in users(:marco)
    get root_path
    assert_response :success
    assert_select "h1", text: "Dashboard"
  end

  test "index does not leak another family's low stock or activity" do
    sign_in users(:luigi)
    get dashboard_url
    assert_response :success
    assert_no_match "Nux Vomica", response.body
    assert_no_match "Belladonna", response.body
  end

  test "index shows the empty state for a brand-new family with no remedies" do
    family = Family.create!(name: "New Family")
    user = User.create!(email: "newcomer@test.com", password: "password123", family: family)
    sign_in user

    get dashboard_url
    assert_response :success
    assert_match I18n.t("dashboard.index.empty_title"), response.body
  end

  test "activity renders 200 and merges prescriptions, adjustments, and scans in time order" do
    sign_in users(:marco)

    scan = scan_sessions(:pending_scan)
    scan.update_column(:created_at, 3.days.ago)

    rx = prescriptions(:active_belladonna)
    rx.update_column(:created_at, 2.days.ago)

    adj = inventory_adjustments(:spillage_belladonna)
    adj.update_column(:created_at, 1.day.ago)

    get activity_url
    assert_response :success

    adj_pos = response.body.index("adjusted by")
    rx_pos = response.body.index("prescribed for Marco")
    scan_pos = response.body.index("Scan uploaded by")

    assert adj_pos && rx_pos && scan_pos, "expected all three activity kinds to render"
    assert_operator adj_pos, :<, rx_pos, "most recent (adjustment) should render before the prescription"
    assert_operator rx_pos, :<, scan_pos, "prescription should render before the oldest (scan)"
  end

  test "activity does not leak another family's records" do
    sign_in users(:luigi)
    get activity_url
    assert_response :success
    assert_no_match "Nux Vomica", response.body
    assert_no_match "Belladonna", response.body
  end

  test "activity shows the empty state for a family with no activity" do
    family = Family.create!(name: "New Family")
    user = User.create!(email: "newcomer2@test.com", password: "password123", family: family)
    sign_in user

    get activity_url
    assert_response :success
    assert_match I18n.t("dashboard.activity.empty_title"), response.body
  end
end
