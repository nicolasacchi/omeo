require "test_helper"

class DashboardHelperTest < ActionView::TestCase
  test "a scan outlives the account that uploaded it" do
    event = { kind: :scan_session, record: ScanSession.new(status: :confirmed) }
    assert_equal "Scan uploaded by (account deleted) — confirmed", activity_description(event)
  end
end
