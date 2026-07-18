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

  # Manual entry -- scanning is otherwise the only way to add inventory.
  # remaining_granules is not user-facing here: a freshly hand-added remedy
  # starts full, mirroring what a fresh scan confirmation would produce.
  def new
    @remedy = current_family.remedies.build
  end

  def create
    @remedy = current_family.remedies.build(remedy_create_params)
    @remedy.remaining_granules = @remedy.total_granules if @remedy.total_granules.present?

    if @remedy.save
      redirect_to remedy_path(@remedy), notice: t("flash.remedies.created", name: @remedy.display_name)
    else
      render :new, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordNotUnique
    # Defense-in-depth behind the model's uniqueness validation: a concurrent
    # request for the same [family, name, potency, scale] slipped past the
    # validation's SELECT and hit the DB's unique index on INSERT.
    @remedy.errors.add(:base, t("remedies.errors.duplicate"))
    render :new, status: :unprocessable_entity
  end

  def edit
  end

  def update
    if @remedy.update(remedy_update_params)
      redirect_to inventory_path(@remedy), notice: t("flash.remedies.updated")
    else
      render :edit, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordNotUnique
    @remedy.errors.add(:base, t("remedies.errors.duplicate"))
    render :edit, status: :unprocessable_entity
  end

  private

  def set_remedy
    @remedy = current_family.remedies.find(params[:id])
  end

  def remedy_create_params
    params.require(:remedy).permit(:name, :potency, :scale, :total_granules, :brands)
  end

  def remedy_update_params
    params.require(:remedy).permit(:name, :potency, :scale, :total_granules, :remaining_granules, :brands)
  end

  def inventory_path(remedy)
    remedy_path(remedy)
  end
end
