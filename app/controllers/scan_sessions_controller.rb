class ScanSessionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  SCAN_RATE_LIMIT_PER_MINUTE = 5

  def index
    scope = current_family.scan_sessions.with_attached_image.order(created_at: :desc, id: :desc)
    @pagy, @scan_sessions = paginate(scope)
    @item_counts = ScanItem.where(scan_session_id: @scan_sessions.map(&:id)).group(:scan_session_id).count
    @unclear_counts = ScanItem.to_identify(current_family).group(:scan_session_id).count
  end

  def new
    @scan_session = ScanSession.new
  end

  def create
    if scan_rate_limited?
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
    if @scan_session.pending_review?
      @known_items = @scan_session.known_items
      @rows = @scan_session.numbered_items.partition { |item, _number| item.doubtful? }.flatten(1)
    elsif @scan_session.confirmed?
      @unclear_tubes = @scan_session.unclear_items.sort_by(&:id)
    end
  end

  def retry
    @scan_session = current_family.scan_sessions.find(params[:id])

    if scan_rate_limited?
      redirect_to scan_session_path(@scan_session), alert: t("flash.scan_sessions.rate_limited")
    elsif @scan_session.restart_processing!
      ProcessScanJob.perform_later(@scan_session.id)
      redirect_to scan_session_path(@scan_session), notice: t("flash.scan_sessions.processing")
    else
      redirect_to scan_session_path(@scan_session), alert: t("flash.scan_sessions.not_retryable")
    end
  end

  def confirm
    @scan_session = current_family.scan_sessions.find(params[:id])
    if (merged = @scan_session.confirm_and_merge!(only_new: params[:only_new] == "1"))
      notice = t("flash.scan_sessions.confirmed", added: merged.size)
      left_out = @scan_session.unclear_items.size
      notice += " #{t("flash.scan_sessions.left_out", count: left_out)}" if left_out.positive?
      redirect_to remedies_path, notice: notice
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

  # Uploads and retries each cost a vision call, so they share one budget.
  def scan_rate_limited?
    rate_limited?("web_scan_rate:#{current_user.id}", SCAN_RATE_LIMIT_PER_MINUTE)
  end

  # Per-key sliding-window throttle (mirrors TelegramWebhookController#rate_limited?).
  def rate_limited?(key, limit)
    count = Rails.cache.increment(key, 1, expires_in: 1.minute, initial: 0)
    # Fail open if the cache store can't count (e.g. null_store): a throttle
    # should never drop a legitimate request just because caching is disabled.
    count.present? && count > limit
  end
end
