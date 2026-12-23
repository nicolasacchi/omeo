module Telegram
  # Inline keyboards whose buttons name the record they act on
  # ("scan:add:12", "dose:taken:7"), so a button keeps working long after the
  # chat context expired and can never act on a newer scan or reminder.
  # Presses are handled by Telegram::Callbacks, without the LLM.
  module Keyboards
    module_function

    # Merging adds granules, so when part of the tray is already in inventory
    # the safe choice (only what is new) comes first. Unclear tubes are never
    # merged and so never counted.
    def scan_review(scan_session, locale:)
      total = scan_session.clear_items.size
      fresh = total - scan_session.known_items.size

      rows = []
      rows << [ button("scan_only_new", "scan:new:#{scan_session.id}", locale, count: fresh) ] if fresh.positive? && fresh < total
      rows << [
        if total.positive?
          button("scan_add_all", "scan:add:#{scan_session.id}", locale, count: total)
        else
          button("scan_close", "scan:add:#{scan_session.id}", locale)
        end
      ]
      rows << [ button("scan_cancel", "scan:cancel:#{scan_session.id}", locale) ]
      { inline_keyboard: rows }
    end

    # Once answered, the button of the logged outcome says so and the other one
    # corrects it.
    def dose(reminder, locale:)
      logged = reminder.dose_event&.status
      outcomes = %w[taken skipped].map do |status|
        button("dose_#{status}#{"_logged" if status == logged}", "dose:#{status}:#{reminder.id}", locale)
      end
      rows = [ outcomes ]
      rows << [ button("dose_snooze", "dose:snooze:#{reminder.id}", locale) ] unless logged
      { inline_keyboard: rows }
    end

    def button(key, data, locale, **args)
      { text: I18n.t("telegram.keyboards.#{key}", locale: locale, raise: true, **args), callback_data: data }
    end
  end
end
