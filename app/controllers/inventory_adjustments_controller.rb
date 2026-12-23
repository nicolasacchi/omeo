class InventoryAdjustmentsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def new
    @remedy = current_family.remedies.find(params[:remedy_id])
    @adjustment = InventoryAdjustment.new(previous_granules: @remedy.remaining_granules, new_granules: @remedy.remaining_granules)
  end

  def create
    @remedy = current_family.remedies.find(params[:remedy_id])
    @adjustment = @remedy.adjust_stock!(
      new_granules: Integer(adjustment_params[:new_granules].to_s, 10, exception: false),
      adjustment_type: adjustment_params[:adjustment_type],
      user: current_user,
      reason: adjustment_params[:reason]
    )
    LowStockChecker.check_after_change(@remedy)

    redirect_to remedy_path(@remedy),
      notice: t("flash.inventory_adjustments.adjusted", delta: @adjustment.signed_delta, type: @adjustment.type_label)
  rescue ActiveRecord::RecordInvalid => e
    # Rebuild the (invalid) adjustment carrying its errors so the form re-renders.
    @adjustment = e.record.is_a?(InventoryAdjustment) ? e.record : @remedy.inventory_adjustments.build(adjustment_params)
    render :new, status: :unprocessable_entity
  end

  private

  def adjustment_params
    params.require(:inventory_adjustment).permit(:new_granules, :adjustment_type, :reason)
  end
end
