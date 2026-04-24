class InventoryAdjustmentsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def new
    @remedy = current_family.remedies.find(params[:remedy_id])
    @adjustment = InventoryAdjustment.new(previous_granules: @remedy.remaining_granules, new_granules: @remedy.remaining_granules)
  end

  def create
    @remedy = current_family.remedies.find(params[:remedy_id])
    @adjustment = @remedy.inventory_adjustments.build(adjustment_params)
    @adjustment.family = current_family
    @adjustment.user = current_user

    Remedy.transaction do
      @remedy.lock!
      @adjustment.previous_granules = @remedy.remaining_granules
      @adjustment.delta = @adjustment.new_granules.to_i - @adjustment.previous_granules
      @adjustment.save!
      @remedy.update!(remaining_granules: @adjustment.new_granules)
    end
    LowStockChecker.new(@remedy.reload).check!

    sign = @adjustment.delta >= 0 ? "+" : ""
    redirect_to remedy_path(@remedy), notice: "Stock adjusted: #{sign}#{@adjustment.delta} granules (#{@adjustment.type_label})."
  rescue ActiveRecord::RecordInvalid
    render :new, status: :unprocessable_entity
  end

  private

  def adjustment_params
    params.require(:inventory_adjustment).permit(:new_granules, :adjustment_type, :reason)
  end
end
