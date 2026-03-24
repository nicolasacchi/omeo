namespace :telegram do
  desc "Set Telegram webhook URL"
  task set_webhook: :environment do
    domain = ENV.fetch("APP_DOMAIN", "homeo.scc.im")
    token = ENV.fetch("TELEGRAM_BOT_TOKEN")
    url = "https://#{domain}/telegram/webhook"

    bot = Telegram::Bot::Client.new(token)
    result = bot.api.set_webhook(url: url)
    puts "Webhook set to #{url}: #{result}"
  end

  desc "Get Telegram webhook info"
  task webhook_info: :environment do
    token = ENV.fetch("TELEGRAM_BOT_TOKEN")
    bot = Telegram::Bot::Client.new(token)
    result = bot.api.get_webhook_info
    puts result.inspect
  end

  desc "Remove Telegram webhook"
  task remove_webhook: :environment do
    token = ENV.fetch("TELEGRAM_BOT_TOKEN")
    bot = Telegram::Bot::Client.new(token)
    result = bot.api.delete_webhook
    puts "Webhook removed: #{result}"
  end
end
