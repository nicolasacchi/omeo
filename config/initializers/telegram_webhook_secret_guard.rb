# Refuse to boot in production without a webhook secret — a blank secret
# makes verify_webhook_secret fall open (see TelegramWebhookController).
#
# Skip during Docker build (assets:precompile), which Rails signals via
# SECRET_KEY_BASE_DUMMY. Runtime containers have no such flag set.
Rails.application.config.after_initialize do
  next if ENV["SECRET_KEY_BASE_DUMMY"].present?

  if Rails.env.production? && ENV["TELEGRAM_WEBHOOK_SECRET"].to_s.strip.empty?
    raise "TELEGRAM_WEBHOOK_SECRET must be set in production — refusing to boot without a webhook secret."
  end
end
