class RemediesController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_remedy, only: [ :show, :edit, :update ]

  SORT_OPTIONS = %w[name fill recent].freeze

  def index
    scope = current_family.remedies.order(:name)
    scope = scope.name_matches(params[:q].to_s.strip.first(50)) if params[:q].present?

    @sort = params[:sort].presence_in(SORT_OPTIONS) || "name"
    case @sort
    when "fill"
      scope = scope.by_fill
    when "recent"
      scope = scope.order(updated_at: :desc)
    end

    @pagy, @remedies = pagy(scope)
    @low_stock = current_family.remedies.low_stock(current_family.low_stock_threshold_percent)
  end

  def show
  end

  def edit
  end

  def update
    if @remedy.update(remedy_params)
      redirect_to inventory_path(@remedy), notice: t("flash.remedies.updated")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  private

  def set_remedy
    @remedy = current_family.remedies.find(params[:id])
  end

  def remedy_params
    params.require(:remedy).permit(:remaining_granules, :brands)
  end

  def inventory_path(remedy)
    remedy_path(remedy)
  end
end
