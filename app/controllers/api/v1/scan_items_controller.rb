module Api
  module V1
    class ScanItemsController < BaseController
      rescue_from ScanSession::NotReviewable do |error|
        render_error :conflict, "scan_not_reviewable", error.message
      end
      rescue_from ScanItem::NotUnclear do |error|
        render_error :conflict, "item_not_unclear", error.message
      end

      before_action :set_scan

      def create
        @scan.add_items!(params.to_unsafe_h[:items])
        render_scan
      end

      def update
        @scan.while_reviewable! { find_item.correct!(params.to_unsafe_h) }
        render_scan
      end

      def identify
        remedy = find_item.identify!(params.to_unsafe_h)
        render_data({
          scan: Api::ScanJson.call(@scan.reload, items: true),
          remedy: remedy && Api::RemedyJson.brief(remedy)
        })
      end

      def destroy
        @scan.while_reviewable!(or_confirmed: true) do
          item = find_item
          # A clear item of a confirmed scan is already in the stock.
          raise ScanSession::NotReviewable if @scan.confirmed? && !item.unclear?

          item.destroy!
        end
        render_scan
      end

      private

      def set_scan
        @scan = current_family.scan_sessions.find(params[:scan_id])
      end

      def find_item
        @scan.scan_items.find(params[:id])
      end

      def render_scan
        render_data Api::ScanJson.call(@scan, items: true)
      end
    end
  end
end
