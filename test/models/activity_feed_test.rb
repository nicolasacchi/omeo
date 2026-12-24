require "test_helper"

class ActivityFeedTest < ActiveSupport::TestCase
  test "a cancellation does not claim the token that created the course" do
    course = prescriptions(:active_belladonna)
    course.update_columns(via: "Muse", status: Prescription.statuses[:cancelled], updated_at: 1.hour.from_now)

    events = ActivityFeed.recent(families(:rossi), limit: 50).select { |event| event[:record] == course }
    assert_equal({ prescription_cancelled: nil, prescription_created: "Muse" }, events.to_h { |event| event.values_at(:kind, :via) })
  end

  test "keeps the newest events when there are more than the limit" do
    family = families(:rossi)
    scans = Array.new(3) do |n|
      family.scan_sessions.create!(user: users(:marco), status: :cancelled, created_at: (n + 1).hours.from_now)
    end

    assert_equal scans.last(2).reverse, ActivityFeed.recent(family, limit: 2).map { |event| event[:record] }
  end
end
