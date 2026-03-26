class ClearExpiredConversationsJob < ApplicationJob
  queue_as :default

  def perform
    TelegramConversation.where("expires_at < ?", Time.current).delete_all
  end
end
