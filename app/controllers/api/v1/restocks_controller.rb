module Api
  module V1
    class RestocksController < BaseController
      before_action :set_remedy, except: :index

      # The shopping list: remedies running low plus those someone asked for.
      def index
        remedies = current_family.remedies.to_restock(current_family.low_stock_threshold_percent)
          .preload(:family, active_prescriptions: { dose_events: :reminder }).order(:name, :potency, :scale)
        estimates = Hash.new { |cache, brand| cache[brand] = BrandDefault.estimate_granules(brand) }

        render_page(remedies) do |remedy|
          RemedyJson.call(remedy).merge(
            reasons: [ ("low_stock" if remedy.low_stock?), ("requested" if remedy.restock_requested_at) ].compact,
            suggested_granules: estimates[remedy.brands_list.first]
          )
        end
      end

      def update
        @remedy.update!(restock_requested_at: Time.current) unless @remedy.restock_requested_at
        render_data RemedyJson.call(@remedy)
      end

      def destroy
        @remedy.update!(restock_requested_at: nil)
        render_data RemedyJson.call(@remedy)
      end

      private

      def set_remedy
        @remedy = current_family.remedies.find(params[:remedy_id])
      end
    end
  end
end
