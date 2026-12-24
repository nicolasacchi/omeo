module Telegram
  # Handles the inline buttons under dose reminders.
  class Callbacks
    SNOOZE_PERIOD = 30.minutes

    # What to leave under the pressed message; nil when its buttons are spent.
    attr_reader :keyboard

    def initialize(user, chat_id)
      @user = user
      @chat_id = chat_id
      @family = user.family
    end

    # True when the press was answered; false for a dose this family does not
    # have. That sends no reply, so it reveals nothing about other families'
    # records. Buttons for anything else are still in the chats but do nothing.
    def handle(data)
      text = data.start_with?("dose:") ? handle_dose(data) : t("no_longer_works")
      unless text
        Rails.logger.info("Ignored Telegram callback from user #{@user.id}: #{data.first(50).inspect}")
        return false
      end

      TelegramNotifier.send_message(chat_id: @chat_id, text: text)
      true
    end

    private

    def handle_dose(data)
      action, id = data.match(/\Adose:(taken|skipped|snooze):(\d+)\z/)&.captures
      reminder = Reminder.where(prescription_id: @family.prescriptions.select(:id)).find_by(id: id) if id
      return unless reminder
      return t("dose.prescription_cancelled") if reminder.prescription.cancelled?

      text = action == "snooze" ? snooze(reminder) : record_dose(reminder, action)
      # A wrong tap can be corrected with the other button.
      @keyboard = Keyboards.dose(reminder, locale: @user.locale) if reminder.dose_event
      text
    end

    def snooze(reminder)
      return t("dose.already_recorded") if reminder.dose_event

      # A second press must not push an already snoozed reminder further away.
      reminder.snooze!(SNOOZE_PERIOD) unless reminder.scheduled_at.future?
      t("dose.snoozed", time: reminder.scheduled_at.strftime("%H:%M"))
    end

    def record_dose(reminder, status)
      unless reminder.dose_event&.status == status
        reminder.record_outcome!(status: status, user: @user, source: :telegram)
      end

      prescription = reminder.prescription
      member = prescription.family_member
      remedy = TelegramNotifier.escape_html(prescription.remedy.display_name)
      subject = member ? t("dose.for_member", remedy: remedy, member: TelegramNotifier.escape_html(member.name)) : remedy

      t("dose.#{status}",
        subject: subject, taken: prescription.doses_taken,
        total: prescription.total_scheduled_doses, percent: prescription.adherence_percent)
    end

    def t(key, **args)
      I18n.t("telegram.callbacks.#{key}", locale: @user.locale, raise: true, **args)
    end
  end
end
