class ReapStuckScanSessionsJob < ApplicationJob
  queue_as :default

  STUCK_AFTER = 20.minutes

  # A scan can get wedged in `processing` forever if the worker process died
  # mid-flight (deploy restart, OOM-kill from a decompression bomb, etc.)
  # before either perform's terminal rescue or retry_on's exhaustion block ran
  # to mark it failed — leaving the user staring at a spinner with no recourse.
  # Sweep periodically and flip anything that has been processing too long to
  # :failed, the same terminal, user-facing state the job's own error paths
  # use. STUCK_AFTER (20 minutes) is well beyond the vision call's own
  # timeouts and retry_on's backoff, so this only ever catches genuinely dead
  # jobs, not slow-but-alive ones. Measured from updated_at because retrying an
  # old scan puts it back in `processing` long after it was created.
  def perform
    ScanSession.processing.where(updated_at: ...STUCK_AFTER.ago).find_each do |session|
      reap(session)
    end
  end

  private

  # Rescue per-record so one row failing validation/DB error doesn't abort the
  # rest of the sweep.
  def reap(session)
    session.update!(status: :failed)
    Rails.logger.warn("ReapStuckScanSessionsJob: reaped stuck scan_session #{session.id} (processing since #{session.updated_at})")
    ProcessScanJob.new.notify_telegram_failed(session) if session.telegram?
  rescue => e
    Rails.logger.error("ReapStuckScanSessionsJob: failed to reap scan_session #{session.id}: #{e.class} #{e.message}")
  end
end
