# The family's shopping list: remedies running low plus those someone asked to
# buy again. The list is derived from the remedies themselves, so a remedy that
# is neither low nor requested drops off without any bookkeeping.
class RestocksController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_remedy, except: :index

  GRANULES_RANGE = 1..2000

  def index
    @remedies = current_family.remedies.to_restock(current_family.low_stock_threshold_percent).order(:name, :potency, :scale)
    @granules_by_brand = Hash.new { |estimates, brand| estimates[brand] = BrandDefault.estimate_granules(brand) }
  end

  def create
    @remedy.update!(restock_requested_at: Time.current)
    redirect_back_or_to remedy_path(@remedy), notice: t("flash.restocks.requested", name: @remedy.display_name)
  end

  def update
    granules = Integer(params[:granules].to_s, 10, exception: false)
    unless granules && GRANULES_RANGE.cover?(granules)
      return redirect_back_or_to shopping_list_path,
        alert: t("flash.restocks.invalid_granules", min: GRANULES_RANGE.min, max: GRANULES_RANGE.max)
    end

    @remedy.add_tube!(granules: granules, user: current_user)
    # Resets the alert cooldown on recovery. Skipped while still low: nobody
    # needs a "low stock" message about the tube they have just bought.
    LowStockChecker.check_after_change(@remedy) unless @remedy.low_stock?

    redirect_back_or_to shopping_list_path,
      notice: t("flash.restocks.bought", count: granules, name: @remedy.display_name)
  end

  def destroy
    @remedy.update!(restock_requested_at: nil)
    key = @remedy.low_stock? ? "flash.restocks.request_cleared_still_low" : "flash.restocks.removed"
    redirect_back_or_to shopping_list_path, notice: t(key, name: @remedy.display_name)
  end

  private

  def set_remedy
    @remedy = current_family.remedies.find(params[:remedy_id])
  end
end
