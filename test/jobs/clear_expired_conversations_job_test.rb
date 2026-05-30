require "test_helper"

class ClearExpiredConversationsJobTest < ActiveJob::TestCase
  test "deletes expired conversations and keeps active ones" do
    user = users(:sofia)
    expired = user.telegram_conversations.create!(
      chat_id: "1", flow: "ai_chat", state: {}, expires_at: 1.hour.ago
    )
    active = user.telegram_conversations.create!(
      chat_id: "1", flow: "ai_chat", state: {}, expires_at: 1.hour.from_now
    )

    ClearExpiredConversationsJob.new.perform

    refute TelegramConversation.exists?(expired.id), "expired conversation should be deleted"
    assert TelegramConversation.exists?(active.id), "active conversation should remain"
  end
end
