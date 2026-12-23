require "test_helper"

class SettingsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup { sign_in users(:marco) }

  test "show renders the family settings" do
    get settings_url
    assert_response :success
  end

  test "update changes the low-stock threshold" do
    patch settings_url, params: { family: { low_stock_threshold_percent: 35 } }
    assert_redirected_to settings_path
    assert_equal 35, families(:rossi).reload.low_stock_threshold_percent
  end

  test "generate_telegram_token sets a link token on the current user" do
    assert_nil users(:marco).telegram_link_token
    post generate_telegram_token_settings_url
    assert_redirected_to settings_path
    assert users(:marco).reload.telegram_link_token.present?
  end

  test "settings links to the page that changes the password and deletes the account" do
    get settings_url
    assert_select "#account a[href=?]", edit_user_registration_path
  end

  test "settings names and links the bot when its username is configured" do
    with_bot_username(nil) do
      get settings_url
      assert_select "a[href^='https://t.me/']", count: 0
    end
    with_bot_username("@example_bot") do
      get settings_url
      assert_select "a[href='https://t.me/example_bot']", text: "@example_bot"
    end
  end

  test "unlinking Telegram forgets the chat, an open link token and the bot conversations" do
    marco = users(:marco)
    marco.update!(telegram_chat_id: "777", telegram_link_token: "opentoken")
    bot_chat = marco.telegram_conversations.create!(chat_id: "777", flow: "ai_chat", expires_at: 1.hour.from_now)
    api_chat = marco.telegram_conversations.create!(flow: "api_chat", expires_at: 1.hour.from_now)
    sofias_chat = users(:sofia).telegram_conversations.create!(chat_id: "12345", flow: "ai_chat", expires_at: 1.hour.from_now)
    get settings_url
    assert_select "form[action=?] button", telegram_settings_path, text: "Unlink Telegram"

    delete telegram_settings_url

    assert_redirected_to settings_path
    assert_equal [ nil, nil ], marco.reload.values_at(:telegram_chat_id, :telegram_link_token)
    assert_not TelegramConversation.exists?(bot_chat.id)
    assert_equal [ api_chat, sofias_chat ], TelegramConversation.where(id: [ api_chat.id, sofias_chat.id ]).order(:id)
    assert users(:sofia).reload.telegram_linked?
  end

  private

  def with_bot_username(value)
    previous = ENV["TELEGRAM_BOT_USERNAME"]
    ENV["TELEGRAM_BOT_USERNAME"] = value
    yield
  ensure
    ENV["TELEGRAM_BOT_USERNAME"] = previous
  end
end
