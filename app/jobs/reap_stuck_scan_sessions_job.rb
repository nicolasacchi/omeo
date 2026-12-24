class ReapStuckScanSessionsJob < ApplicationJob
  queue_as :default

  # FetchTelegramPhotoJob needs about 5 minutes at worst: three attempts that run
  # into every timeout, and the waits between them.
  STUCK_AFTER = 10.minutes

  # A scan waits forever for its photo when the job that fetches it was lost: the
  # worker died (deploy restart, OOM kill) or the job hit a bug. Give those up, so
  # that the sender hears about it and can send the photo again.
  def perform
    ScanSession.processing.where(updated_at: ...STUCK_AFTER.ago).find_each do |session|
      reap(session)
    end
  end

  private

  # Rescue per-record so one failing row doesn't abort the rest of the sweep.
  def reap(session)
    Telegram::PhotoInbox.new(session).give_up
    Rails.logger.warn("ReapStuckScanSessionsJob: gave up on scan_session #{session.id} (processing since #{session.updated_at})")
  rescue => e
    Rails.logger.error("ReapStuckScanSessionsJob: failed to reap scan_session #{session.id}: #{e.class} #{e.message}")
  end
end
