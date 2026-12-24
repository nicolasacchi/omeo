require "test_helper"

class DashboardHelperTest < ActionView::TestCase
  test "a scan outlives the account that uploaded it" do
    event = { kind: :scan_session, record: ScanSession.new(status: :confirmed) }
    assert_equal "Scan uploaded by (account deleted) — confirmed", activity_description(event)
  end

  test "an activity names the API token next to the person it acted for" do
    scan = ScanSession.new(status: :confirmed, user: users(:marco), via: "Muse")
    adjustment = InventoryAdjustment.new(remedy: remedies(:belladonna), user: users(:marco), via: "Muse", adjustment_type: :recount, delta: -5)
    course = Prescription.new(remedy: remedies(:belladonna), family_member: family_members(:sofia_member), user: users(:marco), via: "Muse")

    assert_equal "Scan uploaded by marco@test.com via Muse — confirmed", activity_description(kind: :scan_session, record: scan)
    assert_equal "Belladonna 30CH adjusted by marco@test.com via Muse: -5 granules (Recount)",
      activity_description(kind: :inventory_adjustment, record: adjustment)
    assert_equal "Belladonna 30CH prescribed for Sofia by marco@test.com via Muse",
      activity_description(kind: :prescription_created, record: course)
    I18n.with_locale(:it) do
      assert_equal "marco@test.com tramite Muse", recorded_by(course)
    end
  end
end
