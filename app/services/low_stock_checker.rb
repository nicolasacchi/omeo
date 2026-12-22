class LowStockChecker
  def initialize(remedy)
    @remedy = remedy
    @family = remedy.family
  end

  # Convenience for the common "stock was just mutated under a lock, now check"
  # call. Reloads first so the check reads committed values, not a stale
  # in-memory copy — making the reload non-optional at every call site.
  def self.check_after_change(remedy)
    new(remedy.reload).check!
  end

  COOLDOWN = 24.hours

  def check!
    if @remedy.low_stock?
      notify_linked_users if claim_alert!
    else
      # Recovery: once back above threshold, clear the cooldown so the next
      # drop below threshold alerts immediately instead of waiting out a
      # cooldown window that started before the recovery.
      Remedy.where(id: @remedy.id).where.not(last_low_stock_alert_at: nil).update_all(last_low_stock_alert_at: nil)
    end
  end

  private

  # Compare-and-swap the alert timestamp so two concurrent checks (e.g. a web
  # request and a Telegram action racing on the same remedy) can't both pass
  # the cooldown gate and double-alert. Only the caller whose UPDATE actually
  # matched a row (still nil/expired at the moment of the write) proceeds to
  # notify.
  def claim_alert!
    Remedy.where(id: @remedy.id)
      .where("last_low_stock_alert_at IS NULL OR last_low_stock_alert_at < ?", COOLDOWN.ago)
      .update_all(last_low_stock_alert_at: Time.current) == 1
  end

  def notify_linked_users
    @family.users.where.not(telegram_chat_id: nil).find_each do |user|
      TelegramNotifier.send_message(
        chat_id: user.telegram_chat_id,
        text: I18n.t("telegram.delivery.low_stock",
          locale: user.locale, raise: true,
          remedy: TelegramNotifier.escape_html(@remedy.display_name),
          count: @remedy.remaining_granules, percent: @remedy.fill_percentage.to_i)
      )
    end
  end
end
