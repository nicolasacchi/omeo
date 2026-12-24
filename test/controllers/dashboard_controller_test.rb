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

  test "a delivered dose stays on the list until recorded, then shows its outcome" do
    sign_in users(:marco)
    rx = prescriptions(:active_belladonna)
    reminder = rx.reminders.create!(scheduled_at: Time.current.noon, delivered_at: Time.current, channel: :telegram)

    get dashboard_url
    assert_select "#reminder_#{reminder.id}" do
      assert_select "form[action='#{dose_events_path}']", count: 2
      assert_select "input[name=reminder_id][value='#{reminder.id}']", count: 2
      assert_select "input[name=prescription_id][value='#{rx.id}']", count: 2
      assert_select "input[name=status][value=taken]"
      assert_select "input[name=status][value=skipped]"
    end
    assert_equal "1", unrecorded_stat

    post dose_events_url, params: { prescription_id: rx.id, reminder_id: reminder.id, status: "skipped" }

    get dashboard_url
    assert_select "#reminder_#{reminder.id}" do
      assert_select "span", text: "Skipped"
      # Only the way to correct it is left.
      assert_select "form", count: 1
      assert_select "input[name=reminder_id][value='#{reminder.id}']"
      assert_select "input[name=status][value=taken]"
    end
    assert_equal "0", unrecorded_stat
  end

  test "tells about reminders nobody received, only to their family" do
    sign_in users(:marco)
    get dashboard_url
    assert_select "#undelivered_reminders", count: 0

    prescriptions(:active_belladonna).reminders.create!(scheduled_at: 1.hour.ago)
    get dashboard_url
    assert_select "#undelivered_reminders", text: /1 reminder from the last 24 hours was not delivered/
    assert_select "#undelivered_reminders", text: /neither Telegram nor browser notifications/
    assert_select "#undelivered_reminders a[href='#{settings_path}']"

    sign_in users(:luigi)
    get dashboard_url
    assert_select "#undelivered_reminders", count: 0
  end

  test "today's doses exclude cancelled prescriptions, other days and other families" do
    sign_in users(:marco)
    noon = Time.current.noon
    cancelled = prescriptions(:completed_nux)
    cancelled.update!(status: :cancelled)
    foreign = families(:bianchi).prescriptions.create!(remedy: remedies(:bianchi_arnica), user: users(:luigi),
      granules_per_dose: 1, doses_per_day: 1, days: 1)
    cancelled.reminders.create!(scheduled_at: noon, channel: :telegram)
    foreign.reminders.create!(scheduled_at: noon, channel: :telegram)
    prescriptions(:active_belladonna).reminders.create!(scheduled_at: noon - 1.day, channel: :telegram)
    prescriptions(:active_belladonna).reminders.create!(scheduled_at: noon + 1.day, channel: :telegram)

    get dashboard_url

    assert_select "li[id^=reminder_]", count: 0
    assert_equal "0", unrecorded_stat
  end

  test "banner links to the one scan waiting for review, or to the list when there are more" do
    sign_in users(:marco)
    scan = scan_sessions(:pending_scan)

    get dashboard_url
    assert_select "#scans_to_review p", text: "1 scan is waiting for your review."
    assert_select "#scans_to_review a[href='#{scan_session_path(scan)}']"

    families(:rossi).scan_sessions.create!(user: users(:marco), status: :pending_review)
      .scan_items.create!(remedy_name: "Sulphur", potency: "30", scale: "CH")
    get dashboard_url
    assert_select "#scans_to_review p", text: "2 scans are waiting for your review."
    assert_select "#scans_to_review a[href='#{scan_sessions_path}']"

    families(:rossi).scan_sessions.update_all(status: ScanSession.statuses[:confirmed])
    get dashboard_url
    assert_select "#scans_to_review", count: 0
  end

  test "photos to read have their own banner, for their family only" do
    foreign = unread_photo(families(:bianchi))
    sign_in users(:marco)
    get dashboard_url
    assert_select "#photos_to_read", count: 0

    photo = unread_photo(families(:rossi))
    get dashboard_url
    assert_select "#photos_to_read p", text: "1 photo is waiting for your agent to read it."
    assert_select "#photos_to_read a[href='#{scan_session_path(photo)}']"
    assert_select "#scans_to_review p", text: "1 scan is waiting for your review."
    assert_select "a[href='#{scan_session_path(foreign)}']", count: 0

    unread_photo(families(:rossi))
    get dashboard_url
    assert_select "#photos_to_read p", text: "2 photos are waiting for your agent to read them."
    assert_select "#photos_to_read a[href='#{scan_sessions_path}']"
  end

  test "lists the family's remedies expiring within 60 days, soonest first" do
    sign_in users(:marco)
    remedies(:belladonna).update!(expires_on: 60.days.from_now.to_date)
    remedies(:nux_vomica).update!(expires_on: Date.yesterday)
    remedies(:bianchi_arnica).update!(expires_on: Date.yesterday)

    get dashboard_url
    assert_equal [ "Nux Vomica 200K", "Belladonna 30CH" ], css_select("#expiring_remedies a").map(&:text)

    remedies(:belladonna).update!(expires_on: 61.days.from_now.to_date)
    get dashboard_url
    assert_equal [ "Nux Vomica 200K" ], css_select("#expiring_remedies a").map(&:text)
  end

  test "shopping list link counts low and requested remedies" do
    sign_in users(:marco)
    remedies(:belladonna).update!(restock_requested_at: Time.current)
    get dashboard_url
    assert_select "main a[href='#{shopping_list_path}']", text: "Shopping list (2)"
  end

  test "to-dos render in Italian" do
    users(:marco).update!(locale: "it")
    sign_in users(:marco)
    remedies(:belladonna).update!(expires_on: Date.new(2020, 3, 5))
    prescriptions(:active_belladonna).reminders.create!(scheduled_at: Time.current.noon, channel: :telegram)

    get dashboard_url

    assert_response :success
    assert_select "#scans_to_review p", text: "1 scansione in attesa di revisione."
    assert_select "#expiring_remedies span", text: "Scaduto il 05/03/2020"
    assert_select "li button", text: "Presa"
    assert_select "li button", text: "Salta"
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

  private

  def unread_photo(family)
    family.scan_sessions.create!(user: family.users.first, status: :pending_review).tap do |scan|
      scan.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
    end
  end

  # The third stat tile: today's doses nobody has recorded yet.
  def unrecorded_stat
    css_select("p.text-2xl").last.text
  end
end
