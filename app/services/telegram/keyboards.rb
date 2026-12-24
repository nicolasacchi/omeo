module Telegram
  # Inline keyboards whose buttons name the record they act on ("dose:taken:7"),
  # so a button keeps working for as long as it is in the chat and can never act
  # on a newer reminder. Presses are handled by Telegram::Callbacks.
  module Keyboards
    module_function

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

    def button(key, data, locale)
      { text: I18n.t("telegram.keyboards.#{key}", locale: locale, raise: true), callback_data: data }
    end
  end
end
