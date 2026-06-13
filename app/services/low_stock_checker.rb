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

  def check!
    return unless @remedy.low_stock?

    notify_linked_users
  end

  private

  def notify_linked_users
    @family.users.where.not(telegram_chat_id: nil).find_each do |user|
      TelegramNotifier.send_message(
        chat_id: user.telegram_chat_id,
        text: "⚠️ Low stock: #{TelegramNotifier.escape_html(@remedy.display_name)} — #{@remedy.remaining_granules} granules remaining (#{@remedy.fill_percentage.to_i}%)"
      )
    end
  end
end
