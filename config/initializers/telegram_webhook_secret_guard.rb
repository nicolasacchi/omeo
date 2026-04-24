Rails.application.config.after_initialize do
  if Rails.env.production? && ENV["TELEGRAM_WEBHOOK_SECRET"].to_s.strip.empty?
    raise "TELEGRAM_WEBHOOK_SECRET must be set in production — refusing to boot without a webhook secret."
  end
end
