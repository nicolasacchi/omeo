class ScanSessionsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  # Every photo stays on the disk: enough for an album at once, not for a script.
  SCAN_RATE_LIMIT_PER_MINUTE = 30

  def index
    scope = current_family.scan_sessions.with_attached_image.order(created_at: :desc, id: :desc)
    @pagy, @scan_sessions = paginate(scope)
    ids = @scan_sessions.map(&:id)
    @to_read_ids = current_family.scan_sessions.to_read.where(id: ids).ids
    @item_counts = ScanItem.where(scan_session_id: ids).group(:scan_session_id).count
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

    @scan_session = current_family.scan_sessions.build(user: current_user, source: :web, status: :pending_review)
    if save_with_photo
      redirect_to scan_session_path(@scan_session), notice: t("flash.scan_sessions.saved")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def show
    @scan_session = current_family.scan_sessions.find(params[:id])
    if @scan_session.pending_review?
      @known_items = @scan_session.known_items
      @items = @scan_session.scan_items.sort_by(&:id).partition(&:doubtful?).flatten
    elsif @scan_session.confirmed?
      @unclear_tubes = @scan_session.unclear_items.sort_by(&:id)
    end
  end

  def confirm
    @scan_session = current_family.scan_sessions.find(params[:id])
    if (merged = @scan_session.confirm_and_merge!(user: current_user, only_new: params[:only_new] == "1"))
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
    if @scan_session.cancel_unmerged!
      redirect_to remedies_path, notice: t("flash.scan_sessions.cancelled")
    else
      redirect_to scan_session_path(@scan_session), alert: t("flash.scan_sessions.already_processed")
    end
  end

  private

  def save_with_photo
    photo = params[:image]
    unless photo.is_a?(ActionDispatch::Http::UploadedFile)
      @scan_session.errors.add(:image, :blank)
      return false
    end

    @scan_session.image.attach(photo)
    @scan_session.save
  end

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
