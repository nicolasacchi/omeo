module Api
  module V1
    class ScansController < BaseController
      ANALYZE_MODES = %w[internal none].freeze
      CONFIRM_MODES = %w[new all].freeze
      MAX_IMAGE_DIMENSION = 1600

      rescue_from ScanSession::NotReviewable do |error|
        render_error :conflict, "scan_not_reviewable", error.message
      end
      rescue_from JSON::ParserError do
        render_error :bad_request, "invalid_json", "items is not valid JSON."
      end

      before_action :set_scan, except: [ :index, :create ]

      def index
        scope = current_family.scan_sessions.preload(:scan_items, :image_attachment).order(created_at: :desc, id: :desc)
        if params[:status].present?
          unless ScanSession.statuses.key?(params[:status])
            return render_invalid("status", "must be one of #{ScanSession.statuses.keys.join(", ")}")
          end

          scope = scope.where(status: params[:status])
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
        analyze = params.fetch(:analyze, "internal")

        return render_invalid("analyze", "must be internal or none") unless ANALYZE_MODES.include?(analyze)
        return render_invalid("items", "or a photo is required") unless photo || items
        return render_invalid("image", "must be a JPEG, PNG, WEBP, or HEIC image") if photo && !accepted_photo?(photo)

        internal = photo.present? && analyze == "internal"
        # The vision run replaces a scan's items, so it would discard these.
        return render_invalid("analyze", "must be none when items are sent with the photo") if internal && items

        @scan = current_family.scan_sessions.new(
          user: current_user, source: :api, status: internal ? :processing : :pending_review
        )
        @scan.image.attach(photo) if photo
        @scan.scan_items = @scan.read_items(items) if items
        @scan.validate!
        return render_rate_limited if internal && vision_rate_limited?

        @scan.save!
        ProcessScanJob.perform_later(@scan.id) if internal
        render_scan status: :created
      end

      def image
        return render_error(:not_found, "not_found", "This scan has no photo.") unless @scan.image.attached?

        photo = @scan.image.variant(
          resize_to_limit: [ MAX_IMAGE_DIMENSION, MAX_IMAGE_DIMENSION ], format: :jpeg
        ).processed.download
        expires_in 1.hour # private: the photo never changes, but it belongs to the family
        send_data photo, type: "image/jpeg", disposition: "inline"
      rescue Vips::Error
        render_error :not_found, "not_found", "The photo of this scan can't be decoded."
      end

      def retry
        return render_not_retryable unless @scan.retryable?
        return render_rate_limited if vision_rate_limited?
        return render_not_retryable unless @scan.restart_processing!

        ProcessScanJob.perform_later(@scan.id)
        render_scan
      end

      def confirm
        return render_invalid("mode", "must be new or all") unless CONFIRM_MODES.include?(params[:mode])
        raise ScanSession::NotReviewable unless @scan.pending_review?
        return render_invalid("items", "are empty: there is nothing to confirm") if @scan.scan_items.none?

        merged = @scan.confirm_and_merge!(only_new: params[:mode] == "new")
        raise ScanSession::NotReviewable unless merged

        render_data({
          scan: Api::ScanJson.call(@scan, items: true),
          added: merged.uniq.map { |remedy| Api::RemedyJson.brief(remedy) }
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

      def render_not_retryable
        render_error :conflict, "scan_not_retryable", "Only a failed or empty scan with a photo can be analysed again."
      end

      # A multipart upload carries its items as a JSON string.
      def submitted_items
        items = params.to_unsafe_h[:items]
        items.is_a?(String) && items.present? ? JSON.parse(items) : items
      end

      # ScanSession validates the attached type, which falls back to the client's
      # claim when the bytes say nothing. Here the bytes alone decide.
      def accepted_photo?(photo)
        photo.is_a?(ActionDispatch::Http::UploadedFile) &&
          ScanSession::ACCEPTED_CONTENT_TYPES.include?(Marcel::MimeType.for(Pathname(photo.path)))
      end

      # One budget with the web's uploads and retries: each costs a vision call.
      def vision_rate_limited?
        rate_limited?("web_scan_rate:#{current_user.id}", ScanSessionsController::SCAN_RATE_LIMIT_PER_MINUTE)
      end
    end
  end
end
