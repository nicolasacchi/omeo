class ScanItemsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def update
    @scan_item = ScanItem.joins(:scan_session)
      .where(scan_sessions: { family_id: current_family.id })
      .find(params[:id])

    @scan_item.update!(scan_item_params.merge(corrected: true))
    head :ok
  end

  private

  def scan_item_params
    params.require(:scan_item).permit(:remedy_name, :potency, :scale, :brand, :estimated_granules, :tube_type)
  end
end
