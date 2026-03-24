class CheckRemindersJob < ApplicationJob
  queue_as :default

  def perform
    Reminder.due.includes(prescription: [ :remedy, :family_member, { user: :family } ]).find_each do |reminder|
      deliver_reminder(reminder)
    end
  end

  private

  def deliver_reminder(reminder)
    prescription = reminder.prescription
    user = prescription.user
    remedy = prescription.remedy
    member = prescription.family_member

    if reminder.telegram? && user.telegram_chat_id.present?
      text = "💊 Time for "
      text += "#{member.name}'s " if member
      text += "#{remedy.display_name} — #{prescription.granules_per_dose} granules"

      TelegramNotifier.send_message(chat_id: user.telegram_chat_id, text: text)
    end

    reminder.deliver!
  rescue => e
    Rails.logger.error("Reminder delivery failed for #{reminder.id}: #{e.message}")
  end
end
