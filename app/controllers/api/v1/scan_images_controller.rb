module Api
  module V1
    class ScanImagesController < BaseController
      MAX_DIMENSION = 1600

      rescue_from ScanPhoto::Invalid do |error|
        render_invalid error.field, error.message
      end
      rescue_from Vips::Error do
        render_error :not_found, "not_found", "The photo of this scan can't be decoded."
      end

      def show
        image = current_family.scan_sessions.find(params[:scan_id]).image
        return render_error(:not_found, "not_found", "This scan has no photo.") unless image.attached?

        photo = close_up? ? close_up(image) : overview(image)
        expires_in 1.hour # private: the photo never changes, but it belongs to the family
        send_data photo, type: "image/jpeg", disposition: "inline"
      end

      private

      def close_up? = !(params[:region].nil? && params[:rotate].nil?)

      def close_up(image)
        ScanPhoto.new(region: params[:region], rotate: params[:rotate]).render(image.download)
      end

      def overview(image)
        image.variant(resize_to_limit: [ MAX_DIMENSION, MAX_DIMENSION ], format: :jpeg).processed.download
      end
    end
  end
end
