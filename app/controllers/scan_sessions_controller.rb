class ScanSessionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  SCAN_RATE_LIMIT_PER_MINUTE = 5

  def new
    @scan_session = ScanSession.new
  end

  def create
    if rate_limited?("web_scan_rate:#{current_user.id}", SCAN_RATE_LIMIT_PER_MINUTE)
      redirect_to new_scan_session_path, alert: t("flash.scan_sessions.rate_limited")
      return
    end

    @scan_session = current_family.scan_sessions.build(
      user: current_user,
      source: :web,
      status: :processing
    )
    @scan_session.image.attach(params[:image])

    if @scan_session.save
      ProcessScanJob.perform_later(@scan_session.id)
      redirect_to scan_session_path(@scan_session), notice: t("flash.scan_sessions.processing")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def show
    @scan_session = current_family.scan_sessions.find(params[:id])
    @scan_items = @scan_session.scan_items.order(:id)
  end

  def confirm
    @scan_session = current_family.scan_sessions.find(params[:id])
    if @scan_session.confirm_and_merge!
      redirect_to remedies_path, notice: t("flash.scan_sessions.confirmed", added: @scan_session.scan_items.count)
    else
      redirect_to scan_session_path(@scan_session), alert: t("flash.scan_sessions.already_processed")
    end
  end

  def cancel
    @scan_session = current_family.scan_sessions.find(params[:id])
    # Don't undo a completed merge: only a not-yet-confirmed scan can be cancelled.
    if @scan_session.confirmed?
      redirect_to scan_session_path(@scan_session), alert: t("flash.scan_sessions.already_processed")
    else
      @scan_session.cancelled!
      redirect_to remedies_path, notice: t("flash.scan_sessions.cancelled")
    end
  end

  private

  # Per-key sliding-window throttle (mirrors TelegramWebhookController#rate_limited?).
  # Guards the web upload path, which otherwise had no cap while the Telegram
  # photo path is limited to 5/min.
  def rate_limited?(key, limit)
    count = Rails.cache.increment(key, 1, expires_in: 1.minute, initial: 0)
    # Fail open if the cache store can't count (e.g. null_store): a throttle
    # should never drop a legitimate request just because caching is disabled.
    count.present? && count > limit
  end
end
