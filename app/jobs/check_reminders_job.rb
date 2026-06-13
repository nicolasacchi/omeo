class CheckRemindersJob < ApplicationJob
  queue_as :default

  MAX_DELIVERY_ATTEMPTS = 5

  def perform
    Reminder.due.includes(prescription: [ :remedy, :family_member, { user: :family } ]).find_each do |reminder|
      deliver_reminder(reminder)
    end
  end

  private

  # Claim the reminder up front (set delivered_at) so concurrent runs can't
  # double-send. If the Telegram send then fails (transient outage / rejected
  # message), RELEASE the claim and bump delivery_attempts so the next 1-min run
  # retries — capped at MAX_DELIVERY_ATTEMPTS to avoid looping on a permanent
  # failure. Only a confirmed-successful send keeps the delivered_at claim.
  def deliver_reminder(reminder)
    claimed = Reminder.where(id: reminder.id, delivered_at: nil).update_all(delivered_at: Time.current)
    return if claimed.zero?

    prescription = reminder.prescription
    user = prescription.user
    remedy = prescription.remedy
    member = prescription.family_member

    return unless reminder.telegram? && user.telegram_chat_id.present?

    # Dynamic names are interpolated into a parse_mode=HTML message; escape them
    # so a < > & in a member or remedy name can't break tag balance (which makes
    # Telegram reject the whole send and silently drop the dose reminder).
    text = "💊 Time for "
    text += "#{TelegramNotifier.escape_html(member.name)}'s " if member
    text += "#{TelegramNotifier.escape_html(remedy.display_name)} — #{prescription.granules_per_dose} granules"

    return if TelegramNotifier.send_message(chat_id: user.telegram_chat_id, text: text)

    attempts = reminder.delivery_attempts + 1
    if attempts < MAX_DELIVERY_ATTEMPTS
      Reminder.where(id: reminder.id).update_all(delivered_at: nil, delivery_attempts: attempts)
    else
      Reminder.where(id: reminder.id).update_all(delivery_attempts: attempts)
      Rails.logger.error("Reminder #{reminder.id} giving up after #{attempts} send attempts")
    end
  rescue => e
    Rails.logger.error("Reminder delivery failed for #{reminder.id}: #{e.class} #{e.message}")
  end
end
