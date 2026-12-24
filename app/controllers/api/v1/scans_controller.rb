module Api
  module V1
    class ScansController < BaseController
      CONFIRM_MODES = %w[new all].freeze
      # Lets whole albums through, but not a client that fills the disk.
      PHOTOS_PER_HOUR = 60

      rescue_from ScanSession::NotReviewable do |error|
        render_error :conflict, "scan_not_reviewable", error.message
      end
      rescue_from JSON::ParserError do
        render_error :bad_request, "invalid_json", "items is not valid JSON."
      end

      before_action :set_scan, except: [ :index, :create ]

      def index
        scope = current_family.scan_sessions.preload(:scan_items, image_attachment: :blob).order(created_at: :desc, id: :desc)
        if params[:status].present?
          unless ScanSession.statuses.key?(params[:status])
            return render_invalid("status", "must be one of #{ScanSession.statuses.keys.join(", ")}")
          end

          scope = scope.where(status: params[:status])
        end
        if params[:to_read].present?
          return render_invalid("to_read", "must be true or false") unless %w[true false].include?(params[:to_read])

          scope = scope.to_read if params[:to_read] == "true"
        end

        inventory = ScanSession.inventory_keys(current_family)
        render_page(scope) { |scan| Api::ScanJson.call(scan, inventory: inventory) }
      end

      def show
        render_scan
      end

      def create
        photo = params[:image].presence
        items = submitted_items.presence
        return render_invalid("items", "or a photo is required") unless photo || items
        return render_invalid("image", "must be an uploaded file") unless photo.nil? || photo.is_a?(ActionDispatch::Http::UploadedFile)

        @scan = current_family.scan_sessions.new(user: current_user, source: :api, status: :pending_review)
        @scan.scan_items = @scan.read_items(items) if items
        return render_too_many_photos if photo && too_many_photos?

        @scan.image.attach(photo) if photo
        @scan.save!
        render_scan status: :created
      end

      def confirm
        return render_invalid("mode", "must be new or all") unless CONFIRM_MODES.include?(params[:mode])
        raise ScanSession::NotReviewable unless @scan.pending_review?
        return render_invalid("items", "are empty: there is nothing to confirm") if @scan.scan_items.none?

        merged = @scan.confirm_and_merge!(user: current_user, only_new: params[:mode] == "new")
        raise ScanSession::NotReviewable unless merged

        render_data({
          scan: Api::ScanJson.call(@scan, items: true),
          added: merged.tally.map { |remedy, tubes| Api::RemedyJson.brief(remedy).merge(tubes: tubes) }
        })
      end

      def cancel
        raise ScanSession::NotReviewable unless @scan.cancel_unmerged!

        render_scan
      end

      private

      def set_scan
        @scan = current_family.scan_sessions.find(params[:id])
      end

      def render_scan(status: :ok)
        render_data Api::ScanJson.call(@scan, items: true), status: status
      end

      def too_many_photos?
        rate_limited?("api_photos:#{current_user.id}", PHOTOS_PER_HOUR, within: 1.hour)
      end

      def render_too_many_photos
        render_rate_limited "At most #{PHOTOS_PER_HOUR} photos an hour. Retry later.", retry_after: 1.hour
      end

      # A multipart upload carries its items as a JSON string.
      def submitted_items
        items = params.to_unsafe_h[:items]
        items.is_a?(String) && items.present? ? JSON.parse(items) : items
      end
    end
  end
end
