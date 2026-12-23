require "test_helper"

module Telegram
  class PhotoLabelTest < ActiveSupport::TestCase
    setup do
      @sofia = users(:sofia)
    end

    test "photos are numbered by day while several are open, in the user's language" do
      open_scan(created_at: 1.day.ago)
      first, second = open_scan, open_scan(status: :processing)

      assert_equal "📷 Photo 1 of today", PhotoLabel.for(first)
      assert_equal "📷 Photo 2 of today", PhotoLabel.for(second)

      @sofia.update!(locale: "it")
      assert_equal "📷 Foto 2 di oggi", PhotoLabel.for(second.reload)
    end

    test "a photo that is the only one open has no label" do
      first, second = open_scan, open_scan
      first.confirmed!

      assert_nil PhotoLabel.for(second)
    end

    private

    def open_scan(status: :pending_review, **attributes)
      scan = @sofia.family.scan_sessions.create!(user: @sofia, source: :telegram, status: status, **attributes)
      @sofia.telegram_conversations.create!(
        chat_id: @sofia.telegram_chat_id, flow: "scan_correction", scan_session: scan,
        state: { "scan_session_id" => scan.id }, expires_at: 30.minutes.from_now
      )
      scan
    end
  end
end
