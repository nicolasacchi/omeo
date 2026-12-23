class ScanItemsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def update
    @scan_item = find_scan_item
    was_unclear = @scan_item.unclear?

    @scan_item.scan_session.while_reviewable! { @scan_item.correct!(changes) }
    # 205 asks the inline editor to reload: the badge and the button counts changed.
    head @scan_item.unclear? == was_unclear ? :ok : :reset_content
  rescue ScanSession::NotReviewable
    head :conflict
  end

  # Per-row "skip": removes a single detected tube from the review table so it
  # is excluded from the eventual merge, without forcing the user to cancel
  # (and lose) the whole scan.
  def destroy
    @scan_item = find_scan_item
    scan_session = @scan_item.scan_session
    @scan_item.destroy!
    redirect_to scan_session_path(scan_session), notice: t("flash.scan_items.removed")
  end

  private

  # Mirrors the #update tenant scoping: a scan item is only reachable through
  # a scan_session that belongs to the current family.
  def find_scan_item
    ScanItem.joins(:scan_session)
      .where(scan_sessions: { family_id: current_family.id })
      .find(params[:id])
  end

  # The inline editor sends the whole row on every edit, as text.
  def changes
    changed = scan_item_params.to_h.reject { |field, value| value.to_s == @scan_item[field].to_s }
    if (granules = changed["estimated_granules"])
      changed["estimated_granules"] = Integer(granules, exception: false) || granules.presence
    end
    # A corrected name settles the doubt about it; missing values still keep the tube unclear.
    changed["unclear"] = false if changed.key?("remedy_name")
    changed
  end

  def scan_item_params
    params.require(:scan_item).permit(:remedy_name, :potency, :scale, :brand, :estimated_granules, :tube_type, :unclear)
  end
end
