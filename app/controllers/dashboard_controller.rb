# The signed-in landing page (review P2: previously the raw inventory grid).
# #index is a compact "what needs my attention" snapshot; #activity is the
# fuller reverse-chronological family activity log linked from it.
class DashboardController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  # Small preview slice shown inline on the dashboard, below the full feed cap.
  RECENT_ACTIVITY_PREVIEW_LIMIT = 5
  ACTIVITY_FEED_LIMIT = 50

  def index
    @active_prescriptions_count = current_family.prescriptions.active.count
    @low_stock = current_family.remedies.low_stock(current_family.low_stock_threshold_percent).order(:name)
    @to_restock_count = current_family.remedies.to_restock(current_family.low_stock_threshold_percent).count
    @expiring = current_family.remedies.expiring_within(Remedy::EXPIRY_WARNING).order(:expires_on, :name).to_a
    @photos_to_read = current_family.scan_sessions.to_read.order(created_at: :desc).ids
    @scans_to_review = current_family.scan_sessions.to_review.order(created_at: :desc).ids
    @todays_reminders = todays_reminders
    @unrecorded_doses_count = @todays_reminders.count { |reminder| reminder.dose_event.nil? }
    @undelivered_reminders_count = Reminder.undelivered.where(prescriptions: { family_id: current_family.id }).count
    @reminder_channels = Reminder.channels_for(current_user)
    @recent_activity = ActivityFeed.recent(current_family, limit: RECENT_ACTIVITY_PREVIEW_LIMIT)
    @has_remedies = current_family.remedies.exists?
  end

  def activity
    @activity = ActivityFeed.recent(current_family, limit: ACTIVITY_FEED_LIMIT)
  end

  private

  # Reminders table has no family_id column -- tenant scoping goes through
  # the owning prescription, which does. Delivery is irrelevant here: a dose
  # stays on the list all day so it can still be recorded after the notification.
  def todays_reminders
    Reminder.joins(:prescription)
      .where(prescriptions: { family_id: current_family.id })
      .where.not(prescriptions: { status: :cancelled })
      .where(scheduled_at: Time.current.all_day)
      .preload(:dose_event, prescription: [ :remedy, :family_member ])
      .order(:scheduled_at)
      .to_a
  end
end
