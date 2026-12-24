# What happened in a family lately: prescriptions (created + cancelled
# transitions), inventory adjustments and scan sessions merged into one
# reverse-chronological list of { kind:, record:, at:, via: }. `via` is the API
# token that did it; for a cancellation nobody knows, since a prescription
# remembers only how it was created.
module ActivityFeed
  # Each source is independently ordered and pre-limited to `limit` records
  # before merging -- any event that would land in the merged top-`limit`
  # must already be among the top-`limit` of its own source (more sources
  # can only push it down, never up), so this can't drop a real top result.
  # Prescriptions are ordered by creation, not last update, so a course
  # cancelled long after it was created may not resurface here for a small
  # limit -- an accepted tradeoff for a capped "recent activity" list.
  def self.recent(family, limit:)
    prescriptions = family.prescriptions.includes(:remedy, :family_member, :user)
      .order(created_at: :desc).limit(limit)
    adjustments = family.inventory_adjustments.includes(:remedy, :user)
      .order(created_at: :desc).limit(limit)
    scans = family.scan_sessions.includes(:user)
      .order(created_at: :desc).limit(limit)

    events = []
    prescriptions.each do |rx|
      events << { kind: :prescription_created, record: rx, at: rx.created_at, via: rx.via }
      events << { kind: :prescription_cancelled, record: rx, at: rx.updated_at, via: nil } if rx.cancelled?
    end
    adjustments.each { |adj| events << { kind: :inventory_adjustment, record: adj, at: adj.created_at, via: adj.via } }
    scans.each { |scan| events << { kind: :scan_session, record: scan, at: scan.created_at, via: scan.via } }

    events.sort_by { |event| event[:at] }.reverse.first(limit)
  end
end
