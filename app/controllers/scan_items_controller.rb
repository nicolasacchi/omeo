class ScanItemsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def update
    @scan_item = find_scan_item

    @scan_item.update!(scan_item_params.merge(corrected: true))
    head :ok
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

  def scan_item_params
    params.require(:scan_item).permit(:remedy_name, :potency, :scale, :brand, :estimated_granules, :tube_type)
  end
end
