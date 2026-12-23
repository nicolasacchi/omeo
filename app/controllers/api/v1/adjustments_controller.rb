module Api
  module V1
    class AdjustmentsController < BaseController
      CHANGES = %i[new_granules delta fraction_remaining].freeze
      MAX_REASON_LENGTH = 500

      before_action :set_remedy

      def index
        adjustments = @remedy.inventory_adjustments.preload(:user).order(created_at: :desc, id: :desc)
        render_page(adjustments) { |adjustment| AdjustmentJson.call(adjustment) }
      end

      def create
        raise ActionController::ParameterMissing.new(:type, params.keys) unless params.key?(:type)

        types = InventoryAdjustment::MANUAL_TYPES
        return render_invalid(:type, "must be one of #{types.join(", ")}") unless types.include?(params[:type])

        reason = params[:reason]
        unless reason.nil? || (reason.is_a?(String) && reason.length <= MAX_REASON_LENGTH)
          return render_invalid(:reason, "must be a text of at most #{MAX_REASON_LENGTH} characters")
        end

        change, *others = CHANGES.reject { |name| params[name].nil? }
        if change.nil? || others.any?
          return render_invalid(:new_granules, "or delta or fraction_remaining is required, exactly one of them")
        end

        amount = parse_amount(change)
        return if performed?

        adjustment = adjust(change, amount, reason)
        unless adjustment
          return render_invalid(change, "must leave the stock between 0 and #{@remedy.total_granules} granules " \
            "(now #{@remedy.remaining_granules}, and #{@remedy.booked_granules} booked for running courses)")
        end

        LowStockChecker.check_after_change(@remedy)
        render_data({ adjustment: AdjustmentJson.call(adjustment), remedy: RemedyJson.call(@remedy) }, status: :created)
      end

      private

      def set_remedy
        @remedy = current_family.remedies.find(params[:remedy_id])
      end

      def parse_amount(change)
        if change == :fraction_remaining
          fraction = Float(params[change].to_s, exception: false)
          fraction&.between?(0, 1) ? fraction : render_invalid(change, "must be a number from 0 to 1")
        else
          Integer(params[change].to_s, 10, exception: false) || render_invalid(change, "must be a whole number")
        end
      end

      # nil when the result would not fit the capacity. Locked first: a delta
      # counts from the stock as it is now, not as it was when the request came in.
      def adjust(change, amount, reason)
        Remedy.transaction do
          @remedy.lock!
          new_granules =
            case change
            when :new_granules then amount
            when :delta then @remedy.remaining_granules + amount
            when :fraction_remaining then @remedy.stock_at_fraction(amount)
            end
          next unless (0..@remedy.total_granules).cover?(new_granules)

          @remedy.adjust_stock!(new_granules: new_granules, adjustment_type: params[:type], user: current_user, reason: reason.presence)
        end
      end
    end
  end
end
