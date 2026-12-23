module Api
  module V1
    # Tubes whose label could not be read, waiting for someone holding them.
    class UnclearTubesController < BaseController
      def index
        tubes = ScanItem.to_identify(current_family).preload(scan_session: :image_attachment)
          .order("scan_sessions.created_at DESC, scan_sessions.id DESC, scan_items.id")
        render_page(tubes) { |item| ScanJson.unclear_tube(item) }
      end
    end
  end
end
