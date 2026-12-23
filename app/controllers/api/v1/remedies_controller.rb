module Api
  module V1
    class RemediesController < BaseController
      REQUIRED_FIELDS = %i[name potency scale total_granules].freeze
      FLAG_FILTERS = %i[low_stock to_restock].freeze
      SORTS = %w[name fill recent].freeze
      EXPIRING_DAYS = 0..36_500
      # Far above any real stock; keeps absurd numbers away from the integer column.
      GRANULES = 0..1_000_000

      before_action :validate_filters, only: :index
      before_action :set_remedy, only: [ :show, :update, :destroy, :finish ]

      def index
        remedies = current_family.remedies.preload(:family, active_prescriptions: { dose_events: :reminder })
        render_page(sorted(filtered(remedies))) { |remedy| RemedyJson.call(remedy) }
      end

      def show
        render_data RemedyJson.call(@remedy)
      end

      def create
        missing = REQUIRED_FIELDS.find { |field| !params.key?(field) }
        raise ActionController::ParameterMissing.new(missing, params.keys) if missing

        remedy = current_family.remedies.build
        save_or_conflict(remedy) do
          assign_fields(remedy)
          remedy.remaining_granules = remedy.total_granules if params[:remaining_granules].nil?
        end or return
        render_data RemedyJson.call(remedy), status: :created
      end

      def update
        # Under a lock, so that a new capacity is checked against the current stock.
        save_or_conflict(@remedy) do
          @remedy.lock!
          assign_fields(@remedy)
        end or return
        render_data RemedyJson.call(@remedy)
      end

      def destroy
        if @remedy.destroy
          render_data({ deleted: true })
        else
          render_error :conflict, "in_use", "#{@remedy.display_name} has prescriptions or adjustments and cannot be deleted. " \
            "If its last tube is empty, finish it instead: POST /remedies/#{@remedy.id}/finish keeps the history."
        end
      end

      def finish
        @remedy.finish!(user: current_user)
        render_data RemedyJson.call(@remedy)
      rescue Remedy::RunningCourse => error
        render_error :conflict, "in_use", "#{error.message}.", details: { prescription_ids: @remedy.active_prescriptions.ids }
      end

      private

      def set_remedy
        @remedy = current_family.remedies.find(params[:id])
      end

      def validate_filters
        flag = FLAG_FILTERS.find { |name| params[name].present? && %w[true false].exclude?(params[name]) }
        return render_invalid(flag, "must be true or false") if flag

        if params[:expiring_days].present? && !EXPIRING_DAYS.cover?(whole_number(params[:expiring_days]))
          return render_invalid(:expiring_days, "must be a whole number from #{EXPIRING_DAYS.min} to #{EXPIRING_DAYS.max}")
        end

        render_invalid(:sort, "must be one of #{SORTS.join(", ")}") if params[:sort].present? && SORTS.exclude?(params[:sort])
      end

      def filtered(scope)
        threshold = current_family.low_stock_threshold_percent
        scope = scope.search(params[:q])
        scope = with_name(scope, params[:name].to_s.squish) if params[:name].present?
        scope = scope.with_dilution(params[:potency], params[:scale])
        scope = scope.where(location: params[:location].to_s.squish) if params[:location].present?
        scope = scope.low_stock(threshold) if params[:low_stock] == "true"
        scope = scope.to_restock(threshold) if params[:to_restock] == "true"
        scope = scope.expiring_within(whole_number(params[:expiring_days]).days) if params[:expiring_days].present?
        scope
      end

      # As typed too: the inventory may hold a name the dictionary would rewrite.
      def with_name(scope, name)
        scope.where("name COLLATE NOCASE IN (?)", [ name, RemedyNormalizer.normalize(name) ].compact)
      end

      def sorted(scope)
        case params[:sort]
        when "fill" then scope.by_fill.order(:id)
        when "recent" then scope.order(updated_at: :desc, id: :desc)
        else scope.order(:name, :potency, :scale)
        end
      end

      # Saves what the block assigned. Answers 409 with the existing remedy, and
      # returns nil, when another one already has this name, potency and scale.
      def save_or_conflict(remedy)
        Remedy.transaction do
          yield
          remedy.save!
        end
        remedy
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
        raise if error.is_a?(ActiveRecord::RecordInvalid) && !remedy.errors.of_kind?(:name, :taken)

        existing = current_family.remedies.find_by(name: remedy.name, potency: remedy.potency, scale: remedy.scale)
        raise unless existing

        render_error :conflict, "already_exists", "#{existing.display_name} is already in the inventory.",
          details: { id: [ existing.id ] }
        nil
      end

      # Only the fields the request carries. Reports every unusable value at once.
      def assign_fields(remedy)
        assign(remedy, :name, "must be a non-empty text") { |value| RemedyNormalizer.normalize(value) if value.is_a?(String) }
        assign(remedy, :potency, "must be a non-empty text") { |value| value.to_s.strip.presence if value.is_a?(String) || value.is_a?(Integer) }
        assign(remedy, :scale, "must be one of #{scales.join(", ")}") { |value| scales.find { |scale| scale == value.to_s.strip.upcase } }

        granules_message = "must be a whole number from #{GRANULES.min} to #{GRANULES.max}"
        assign(remedy, :total_granules, granules_message) { |value| granules(value) }
        unless remedy.new_record? && params[:remaining_granules].nil?
          assign(remedy, :remaining_granules, granules_message) { |value| granules(value) }
        end

        assign_optional(remedy, :brands, "must be a list of names without commas") { |value| joined_brands(value) }
        assign_optional(remedy, :location, "must be a text") { |value| value if value.is_a?(String) }
        assign_optional(remedy, :expires_on, "must be a date like 2027-06-30") { |value| date(value) }

        raise ActiveRecord::RecordInvalid, remedy if remedy.errors.any?
      end

      # The block turns the given value into the stored one, or nil if it can't be.
      def assign(remedy, field, message)
        return unless params.key?(field)

        value = yield params[field]
        value.nil? ? remedy.errors.add(field, message) : remedy[field] = value
      end

      def assign_optional(remedy, field, message, &)
        if params.key?(field) && params[field].nil?
          remedy[field] = nil
        else
          assign(remedy, field, message, &)
        end
      end

      def scales = Vision::BaseAdapter::CANONICAL_SCALES

      def whole_number(value)
        Integer(value.to_s, 10, exception: false)
      end

      def granules(value)
        number = whole_number(value)
        number if GRANULES.cover?(number)
      end

      # Brands are stored comma separated, so a comma would split one in two.
      def joined_brands(value)
        return unless value.is_a?(Array) && value.all? { |brand| brand.is_a?(String) && brand.present? && brand.exclude?(",") }

        value.map(&:squish).uniq(&:downcase).join(", ")
      end

      def date(value)
        Date.iso8601(value) if value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      rescue Date::Error
        nil
      end
    end
  end
end
