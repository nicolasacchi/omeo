module Api
  module V1
    # Newly bought tubes of a remedy the inventory already has.
    class TubesController < BaseController
      MAX_GRANULES = 2000

      def create
        remedy = current_family.remedies.find(params[:remedy_id])
        granules = params[:granules].nil? ? BrandDefault.estimate_granules(remedy.brands_list.first) : whole_number(params[:granules])
        return render_invalid(:granules, "must be a whole number from 1 to #{MAX_GRANULES}") unless (1..MAX_GRANULES).cover?(granules)

        tubes = params[:tubes].nil? ? 1 : whole_number(params[:tubes])
        unless tubes&.positive? && granules * tubes <= MAX_GRANULES
          return render_invalid(:tubes, "must be a whole number from 1, for at most #{MAX_GRANULES} granules in total")
        end

        adjustment = remedy.add_tube!(granules: granules * tubes, tube_size: granules, user: current_user)
        # Resets the alert cooldown on recovery. Skipped while still low: nobody
        # needs a "low stock" message about the tube they have just bought.
        LowStockChecker.check_after_change(remedy) unless remedy.low_stock?

        render_data({ adjustment: AdjustmentJson.call(adjustment), remedy: RemedyJson.call(remedy) }, status: :created)
      end

      private

      def whole_number(value)
        Integer(value.to_s, 10, exception: false)
      end
    end
  end
end
