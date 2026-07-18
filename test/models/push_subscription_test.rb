require "test_helper"

class PushSubscriptionTest < ActiveSupport::TestCase
  setup do
    @user = users(:marco)
  end

  test "valid subscription saves successfully" do
    sub = PushSubscription.new(user: @user, endpoint: "https://push.example.com/1", p256dh_key: "p256dh-key", auth_key: "auth-key")
    assert sub.valid?
  end

  test "requires endpoint" do
    sub = PushSubscription.new(user: @user, p256dh_key: "p256dh-key", auth_key: "auth-key")
    refute sub.valid?
    assert_includes sub.errors[:endpoint], "can't be blank"
  end

  test "requires p256dh_key" do
    sub = PushSubscription.new(user: @user, endpoint: "https://push.example.com/2", auth_key: "auth-key")
    refute sub.valid?
    assert_includes sub.errors[:p256dh_key], "can't be blank"
  end

  test "requires auth_key" do
    sub = PushSubscription.new(user: @user, endpoint: "https://push.example.com/3", p256dh_key: "p256dh-key")
    refute sub.valid?
    assert_includes sub.errors[:auth_key], "can't be blank"
  end

  test "requires a unique endpoint" do
    PushSubscription.create!(user: @user, endpoint: "https://push.example.com/dup", p256dh_key: "p256dh-key", auth_key: "auth-key")
    dup = PushSubscription.new(user: users(:sofia), endpoint: "https://push.example.com/dup", p256dh_key: "other-key", auth_key: "other-auth")
    refute dup.valid?
    assert_includes dup.errors[:endpoint], "has already been taken"
  end

  test "destroying a user destroys their push subscriptions" do
    sub = PushSubscription.create!(user: @user, endpoint: "https://push.example.com/destroy", p256dh_key: "p256dh-key", auth_key: "auth-key")
    @user.destroy
    refute PushSubscription.exists?(sub.id)
  end
end
