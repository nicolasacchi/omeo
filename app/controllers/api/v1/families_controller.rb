module Api
  module V1
    class FamiliesController < BaseController
      def show
        render_data family_json
      end

      def update
        current_family.update!(params.permit(:name, :low_stock_threshold_percent))
        render_data family_json
      end
    end
  end
end
