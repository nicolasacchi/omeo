module Telegram
  # Handles inline button presses without the LLM: there is nothing to
  # interpret, and a stale press must never be reclassified into another action.
  class Callbacks
    SNOOZE_PERIOD = 30.minutes

    # What to leave under the pressed message; nil when its buttons are spent.
    attr_reader :keyboard

    # See AiRouter for `notifier` and `flow`.
    def initialize(user, chat_id, notifier: TelegramNotifier, flow: "ai_chat")
      @user = user
      @chat_id = chat_id
      @notifier = notifier
      @flow = flow
      @family = user.family
    end

    # True when the press was handled; false when the data is unknown or names a
    # record this family does not have. The latter sends no reply, so it reveals
    # nothing about other families' records.
    def handle(data)
      return true if AiRouter.new(@user, @chat_id, notifier: @notifier, flow: @flow).dispatch_callback!(data)

      text =
        case data
        when /\Ascan:(new|add|cancel):(\d+)\z/ then handle_scan($1, $2)
        when /\Adose:(taken|skipped|snooze):(\d+)\z/ then handle_dose($1, $2)
        end

      unless text
        Rails.logger.info("Ignored Telegram callback from user #{@user.id}: #{data.first(50).inspect}")
        return false
      end

      @notifier.send_message(chat_id: @chat_id, text: text)
      true
    end

    private

    def handle_scan(action, id)
      scan = @family.scan_sessions.find_by(id: id)
      return unless scan

      text = action == "cancel" ? cancel_scan(scan) : confirm_scan(scan, only_new: action == "new")
      # A scan still processing keeps its conversation: the review is sent there.
      if scan.confirmed? || scan.cancelled?
        TelegramConversation.where(flow: "scan_correction", scan_session_id: scan.id).destroy_all
      end
      [ PhotoLabel.for(scan), text ].compact.join("\n")
    end

    def confirm_scan(scan, only_new:)
      merged = scan.confirm_and_merge!(only_new: only_new)
      return scan_unavailable(scan) unless merged

      text = merged.empty? ? t("scan.nothing_added") : t("scan.added", count: merged.size)
      left_out = scan.unclear_items.size
      left_out.zero? ? text : "#{text}\n#{t("scan.left_out", count: left_out)}"
    end

    def cancel_scan(scan)
      cancelled = @family.scan_sessions.pending_review.where(id: scan.id)
        .update_all(status: :cancelled, updated_at: Time.current) == 1
      scan.reload
      cancelled ? t("scan.cancelled") : scan_unavailable(scan)
    end

    def scan_unavailable(scan)
      if scan.confirmed?
        t("scan.already_confirmed")
      elsif scan.cancelled?
        t("scan.already_cancelled")
      else
        t("scan.not_ready")
      end
    end

    def handle_dose(action, id)
      reminder = Reminder.where(prescription_id: @family.prescriptions.select(:id)).find_by(id: id)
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
        reminder.record_outcome!(status: status, user: @user, source: AiRouter::FLOW_SOURCES.fetch(@flow))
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
