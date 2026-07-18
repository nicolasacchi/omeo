# The signed-in landing page (review P2: previously the raw inventory grid).
# #index is a compact "what needs my attention" snapshot; #activity is the
# fuller reverse-chronological family activity log linked from it.
#
# Deliberately scoped to models that already exist: remedies, prescriptions,
# reminders, inventory_adjustments, scan_sessions. Dose adherence
# (DoseEvent-backed) is a separate in-flight feature and is NOT referenced
# here -- a later pass folds it into this dashboard.
class DashboardController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  # Small preview slice shown inline on the dashboard, below the full feed cap.
  RECENT_ACTIVITY_PREVIEW_LIMIT = 5
  ACTIVITY_FEED_LIMIT = 50

  def index
    @active_prescriptions_count = current_family.prescriptions.active.count
    @low_stock = current_family.remedies.low_stock(current_family.low_stock_threshold_percent).order(:name)
    @todays_reminders = todays_reminders
    @recent_activity = activity_feed(limit: RECENT_ACTIVITY_PREVIEW_LIMIT)
    @has_remedies = current_family.remedies.exists?
  end

  def activity
    @activity = activity_feed(limit: ACTIVITY_FEED_LIMIT)
  end

  private

  # Reminders table has no family_id column -- tenant scoping goes through
  # the owning prescription, which does.
  def todays_reminders
    Reminder.joins(:prescription)
      .where(prescriptions: { family_id: current_family.id })
      .where(delivered_at: nil)
      .where(scheduled_at: Time.current.all_day)
      .includes(prescription: [ :remedy, :family_member ])
      .order(:scheduled_at)
  end

  # Merge recent prescriptions (created + cancelled transitions), inventory
  # adjustments, and scan sessions into one reverse-chronological feed.
  #
  # Each source is independently ordered and pre-limited to `limit` records
  # before merging -- any event that would land in the merged top-`limit`
  # must already be among the top-`limit` of its own source (more sources
  # can only push it down, never up), so this can't drop a real top result.
  # Prescriptions are ordered by creation, not last update, so a course
  # cancelled long after it was created may not resurface here for a small
  # limit -- an accepted tradeoff for a capped "recent activity" list.
  def activity_feed(limit:)
    prescriptions = current_family.prescriptions.includes(:remedy, :family_member, :user)
      .order(created_at: :desc).limit(limit)
    adjustments = current_family.inventory_adjustments.includes(:remedy, :user)
      .order(created_at: :desc).limit(limit)
    scans = current_family.scan_sessions.includes(:user)
      .order(created_at: :desc).limit(limit)

    events = []
    prescriptions.each do |rx|
      events << { kind: :prescription_created, record: rx, at: rx.created_at }
      events << { kind: :prescription_cancelled, record: rx, at: rx.updated_at } if rx.cancelled?
    end
    adjustments.each { |adj| events << { kind: :inventory_adjustment, record: adj, at: adj.created_at } }
    scans.each { |scan| events << { kind: :scan_session, record: scan, at: scan.created_at } }

    events.sort_by { |event| event[:at] }.reverse.first(limit)
  end
end
