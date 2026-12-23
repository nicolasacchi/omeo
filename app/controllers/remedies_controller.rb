class RemediesController < ApplicationController
  # Also for the search results that Turbo loads into the list's frame: with the
  # bare frame layout of turbo-rails, which lacks the tracked stylesheet, Turbo
  # files the pages it leaves under the wrong address and Back shows another list.
  layout "application"

  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_remedy, only: [ :show, :edit, :update, :destroy, :finish ]

  SORT_OPTIONS = %w[name fill recent].freeze

  helper_method :family_locations, :expiry_state, :duplicate_of

  def index
    scope = current_family.remedies.order(:name)
    @query = params[:q].to_s.strip.first(50)
    scope = scope.search(@query) if @query.present?
    @location = params[:location].to_s.squish
    scope = scope.where(location: @location) if @location.present?

    @sort = params[:sort].presence_in(SORT_OPTIONS) || "name"
    case @sort
    when "fill"
      scope = scope.by_fill
    when "recent"
      scope = scope.reorder(updated_at: :desc)
    end

    respond_to do |format|
      format.html do
        @pagy, @remedies = paginate(scope)
        @low_stock = current_family.remedies.low_stock(current_family.low_stock_threshold_percent)
      end
      # Full family inventory, respecting the current sort but NOT paginated --
      # an export is expected to contain everything, not just the current page.
      format.csv do
        send_data inventory_csv(scope),
          filename: "remedium-inventory-#{Time.current.strftime('%Y-%m-%d')}.csv",
          type: "text/csv; charset=utf-8"
      end
    end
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
    @remedy = current_family.remedies.build(remedy_params)
    @remedy.remaining_granules = @remedy.total_granules

    if @remedy.save
      redirect_to remedy_path(@remedy), notice: t("flash.remedies.created", name: @remedy.display_name)
    else
      render :new, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordNotUnique
    # Defense-in-depth behind the model's uniqueness validation: a concurrent
    # request for the same [family, name, potency, scale] slipped past the
    # validation's SELECT and hit the DB's unique index on INSERT.
    @remedy.errors.add(:name, :taken)
    render :new, status: :unprocessable_entity
  end

  def edit
  end

  def update
    # Under a lock, so that a new capacity is checked against the current stock.
    if @remedy.with_lock { @remedy.update(remedy_params) }
      redirect_to inventory_path(@remedy), notice: t("flash.remedies.updated")
    else
      render :edit, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordNotUnique
    @remedy.errors.add(:name, :taken)
    render :edit, status: :unprocessable_entity
  end

  def destroy
    if @remedy.destroy
      redirect_to remedies_path, notice: t("flash.remedies.deleted", name: @remedy.display_name)
    else
      redirect_to remedy_path(@remedy), alert: t("flash.remedies.in_use", name: @remedy.display_name)
    end
  end

  def finish
    @remedy.finish!(user: current_user)
    redirect_to remedy_path(@remedy), notice: t("flash.remedies.finished", name: @remedy.display_name)
  rescue Remedy::RunningCourse
    redirect_to remedy_path(@remedy), alert: t("flash.remedies.running_course", name: @remedy.display_name)
  end

  private

  def set_remedy
    @remedy = current_family.remedies.find(params[:id])
  end

  def family_locations
    @family_locations ||= current_family.remedies.where.not(location: nil).distinct.order(:location).pluck(:location)
  end

  def expiry_state(remedy)
    if remedy.expired?
      :expired
    elsif remedy.expires_on && remedy.expires_on <= Remedy::EXPIRY_WARNING.from_now.to_date
      :soon
    end
  end

  # The remedy that already has the name, potency and scale of a rejected one.
  def duplicate_of(remedy)
    return unless remedy.errors.of_kind?(:name, :taken)

    current_family.remedies.find_by(name: remedy.name, potency: remedy.potency, scale: remedy.scale)
  end

  # A typed name is stored as a scan would store it, or the remedy would be in
  # the inventory twice. One left as it was stays: saving a location must not
  # rename the remedy.
  def remedy_params
    attributes = params.require(:remedy).permit(:name, :potency, :scale, :total_granules, :brands, :location, :expires_on)
    typed = attributes[:name]
    attributes[:name] = RemedyNormalizer.normalize(typed) if typed && typed != @remedy&.name
    attributes
  end

  def inventory_path(remedy)
    remedy_path(remedy)
  end

  # --- CSV export (no pagination; respects the current sort scope) ---
  #
  # Built by hand rather than via Ruby's "csv" stdlib: as of Ruby 3.4, "csv"
  # is a bundled (not default) gem and isn't declared in this app's Gemfile,
  # so `require "csv"` raises LoadError under Bundler. This is a minimal
  # RFC4180-style writer (quote fields containing a comma/quote/newline,
  # double embedded quotes) -- sufficient for the plain scalar columns here.
  def inventory_csv(scope)
    rows = +csv_row(inventory_csv_headers)
    scope.each { |remedy| rows << csv_row(inventory_csv_fields(remedy)) }
    rows
  end

  def inventory_csv_headers
    %w[name potency scale remaining_granules total_granules fill_percent brands low_stock location expires_on].map do |key|
      t("export.remedies.headers.#{key}")
    end
  end

  def inventory_csv_fields(remedy)
    [
      remedy.name,
      remedy.potency,
      remedy.scale,
      remedy.remaining_granules,
      remedy.total_granules,
      remedy.fill_percentage,
      remedy.brands,
      remedy.low_stock?(current_family.low_stock_threshold_percent) ? t("export.csv.yes") : t("export.csv.no"),
      remedy.location,
      remedy.expires_on&.iso8601
    ]
  end

  def csv_row(fields)
    fields.map { |field| csv_escape(field) }.join(",") + "\n"
  end

  def csv_escape(field)
    value = field.to_s
    value.match?(/[",\n\r]/) ? %("#{value.gsub('"', '""')}") : value
  end
end
