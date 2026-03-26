namespace :telegram do
  desc "Set Telegram webhook URL"
  task set_webhook: :environment do
    domain = ENV.fetch("APP_DOMAIN", "homeo.scc.im")
    url = "https://#{domain}/telegram/webhook"
    secret = ENV["TELEGRAM_WEBHOOK_SECRET"]

    params = { url: url }
    params[:secret_token] = secret if secret.present?

    api = TelegramNotifier.api
    result = api.set_webhook(**params)
    puts "Webhook set to #{url}#{secret.present? ? ' (with secret)' : ''}: #{result}"
  end

  desc "Get Telegram webhook info"
  task webhook_info: :environment do
    api = TelegramNotifier.api
    result = api.get_webhook_info
    puts result.inspect
  end

  desc "Remove Telegram webhook"
  task remove_webhook: :environment do
    api = TelegramNotifier.api
    result = api.delete_webhook
    puts "Webhook removed: #{result}"
  end
end
