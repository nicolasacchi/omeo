require "test_helper"

class PushSubscriptionsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
  end

  test "create saves a new subscription for the current user" do
    assert_difference -> { PushSubscription.count }, 1 do
      post push_subscriptions_url, params: {
        endpoint: "https://push.example.com/marco-device",
        keys: { p256dh: "p256dh-key", auth: "auth-key" },
        user_agent: "TestAgent/1.0"
      }, as: :json
    end

    assert_response :created
    sub = PushSubscription.find_by(endpoint: "https://push.example.com/marco-device")
    assert_equal users(:marco), sub.user
    assert_equal "p256dh-key", sub.p256dh_key
    assert_equal "auth-key", sub.auth_key
  end

  test "create upserts by endpoint instead of creating a duplicate" do
    post push_subscriptions_url, params: {
      endpoint: "https://push.example.com/dup",
      keys: { p256dh: "old-key", auth: "old-auth" }
    }, as: :json

    assert_no_difference -> { PushSubscription.count } do
      post push_subscriptions_url, params: {
        endpoint: "https://push.example.com/dup",
        keys: { p256dh: "new-key", auth: "new-auth" }
      }, as: :json
    end

    assert_response :created
    sub = PushSubscription.find_by(endpoint: "https://push.example.com/dup")
    assert_equal "new-key", sub.p256dh_key
    assert_equal "new-auth", sub.auth_key
  end

  test "create re-subscribing under a different signed-in user reassigns the endpoint" do
    post push_subscriptions_url, params: {
      endpoint: "https://push.example.com/shared-device",
      keys: { p256dh: "p256dh-key", auth: "auth-key" }
    }, as: :json
    sign_out users(:marco)
    sign_in users(:sofia)

    post push_subscriptions_url, params: {
      endpoint: "https://push.example.com/shared-device",
      keys: { p256dh: "p256dh-key", auth: "auth-key" }
    }, as: :json

    sub = PushSubscription.find_by(endpoint: "https://push.example.com/shared-device")
    assert_equal users(:sofia), sub.user
  end

  test "destroy by numeric id is scoped to the current user" do
    other_sub = PushSubscription.create!(user: users(:sofia), endpoint: "https://push.example.com/sofia", p256dh_key: "k", auth_key: "a")

    delete push_subscription_url(other_sub), as: :json

    assert_response :no_content
    assert PushSubscription.exists?(other_sub.id), "must not delete another user's subscription"
  end

  test "destroy by numeric id removes the current user's subscription" do
    sub = PushSubscription.create!(user: users(:marco), endpoint: "https://push.example.com/marco", p256dh_key: "k", auth_key: "a")

    delete push_subscription_url(sub), as: :json

    assert_response :no_content
    refute PushSubscription.exists?(sub.id)
  end

  test "destroy by endpoint query param removes the current user's subscription" do
    sub = PushSubscription.create!(user: users(:marco), endpoint: "https://push.example.com/by-endpoint", p256dh_key: "k", auth_key: "a")

    delete "#{push_subscription_url("current")}?endpoint=#{CGI.escape(sub.endpoint)}", as: :json

    assert_response :no_content
    refute PushSubscription.exists?(sub.id)
  end

  test "destroy by endpoint query param does not delete another user's subscription" do
    other_sub = PushSubscription.create!(user: users(:sofia), endpoint: "https://push.example.com/sofia-endpoint", p256dh_key: "k", auth_key: "a")

    delete "#{push_subscription_url("current")}?endpoint=#{CGI.escape(other_sub.endpoint)}", as: :json

    assert_response :no_content
    assert PushSubscription.exists?(other_sub.id)
  end

  test "vapid_public_key returns the key when web push is configured" do
    WebPushConfig.singleton_class.define_method(:_orig_configured?, WebPushConfig.method(:configured?))
    WebPushConfig.singleton_class.define_method(:_orig_public_key, WebPushConfig.method(:public_key))
    WebPushConfig.singleton_class.define_method(:configured?) { true }
    WebPushConfig.singleton_class.define_method(:public_key) { "test-vapid-public-key" }

    get push_vapid_public_key_url

    assert_response :success
    assert_equal "test-vapid-public-key", JSON.parse(response.body)["public_key"]
  ensure
    WebPushConfig.singleton_class.define_method(:configured?, WebPushConfig.method(:_orig_configured?))
    WebPushConfig.singleton_class.define_method(:public_key, WebPushConfig.method(:_orig_public_key))
  end

  test "vapid_public_key returns not_found when web push is not configured" do
    refute WebPushConfig.configured?, "test env must be unconfigured by default for this to be meaningful"

    get push_vapid_public_key_url

    assert_response :not_found
  end
end
