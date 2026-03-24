class ClearExpiredConversationsJob < ApplicationJob
  queue_as :default

  def perform
    TelegramConversation.where("expires_at < ?", Time.current).destroy_all
  end
end
