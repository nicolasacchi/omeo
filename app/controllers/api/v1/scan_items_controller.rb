module Api
  module V1
    class ScanItemsController < BaseController
      rescue_from ScanSession::NotReviewable do |error|
        render_error :conflict, "scan_not_reviewable", error.message
      end

      before_action :set_scan

      def create
        @scan.add_items!(params.to_unsafe_h[:items])
        render_scan
      end

      def update
        @scan.while_reviewable! { @scan.scan_items.find(params[:id]).correct!(params.to_unsafe_h) }
        render_scan
      end

      def destroy
        @scan.while_reviewable! { @scan.scan_items.find(params[:id]).destroy! }
        render_scan
      end

      private

      def set_scan
        @scan = current_family.scan_sessions.find(params[:scan_id])
      end

      def render_scan
        render_data Api::ScanJson.call(@scan, items: true)
      end
    end
  end
end
