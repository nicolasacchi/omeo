class RemediesController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_remedy, only: [ :show, :edit, :update ]

  def index
    @remedies = current_family.remedies.order(:name)
    if params[:q].present?
      query = ActiveRecord::Base.sanitize_sql_like(params[:q].to_s.strip.first(50))
      @remedies = @remedies.where("name LIKE ? ESCAPE '\\'", "%#{query}%")
    end

    case params[:sort]
    when "fill"
      @remedies = @remedies.sort_by(&:fill_percentage)
    when "recent"
      @remedies = @remedies.order(updated_at: :desc)
    end

    @low_stock = current_family.remedies.low_stock(current_family.low_stock_threshold_percent)
  end

  def show
  end

  def edit
  end

  def update
    if @remedy.update(remedy_params)
      redirect_to inventory_path(@remedy), notice: "Remedy updated."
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
