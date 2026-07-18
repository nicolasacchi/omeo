require "test_helper"

class TelegramConversationTest < ActiveSupport::TestCase
  setup do
    @user = users(:marco)
  end

  test "claim_pending! returns the payload, removes it from state, and returns nil on a second claim" do
    conv = @user.telegram_conversations.create!(
      chat_id: "1", flow: "ai_chat",
      state: { "messages" => [], "pending_prescription" => { "remedy_id" => 1 } },
      expires_at: 30.minutes.from_now
    )

    payload = conv.claim_pending!("pending_prescription")
    assert_equal({ "remedy_id" => 1 }, payload)
    assert_nil conv.state_data["pending_prescription"], "claim must remove the key from the in-memory state"
    assert_equal({ "messages" => [] }, conv.reload.state_data)

    assert_nil conv.claim_pending!("pending_prescription"), "a second claim on the same key must return nil"
  end

  test "claim_pending! returns nil when nothing is pending" do
    conv = @user.telegram_conversations.create!(
      chat_id: "1", flow: "ai_chat", state: { "messages" => [] }, expires_at: 30.minutes.from_now
    )
    assert_nil conv.claim_pending!("pending_prescription")
  end

  test "claim_pending! loses an optimistic race to a concurrent claim on a separate Ruby object" do
    conv = @user.telegram_conversations.create!(
      chat_id: "1", flow: "ai_chat",
      state: { "messages" => [], "pending_adjustment" => { "remedy_id" => 2 } },
      expires_at: 30.minutes.from_now
    )
    # A second in-memory copy of the same row, standing in for a second
    # "yes" message racing the first (e.g. two rapid Telegram updates).
    racer = TelegramConversation.find(conv.id)

    assert_equal({ "remedy_id" => 2 }, conv.claim_pending!("pending_adjustment"))
    assert_nil racer.claim_pending!("pending_adjustment"), "the CAS must fail because updated_at moved under it"
  end
end
