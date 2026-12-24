require "test_helper"
require "api_test_helper"

# What every endpoint shares: authentication, limits, pagination, idempotency.
class Api::V1::BaseTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  # Keeps claims but never the final answer, like a process killed halfway.
  class DyingStore < ActiveSupport::Cache::MemoryStore
    def write(name, value, options = nil)
      options&.key?(:unless_exist) ? super : true
    end
  end

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
  end

  teardown { Rails.cache = @original_cache }

  # --- authentication ---

  test "a missing, malformed, unknown or revoked token answers 401 in JSON" do
    revoked = api_token
    ApiToken.authenticate(revoked).destroy!

    [ nil, "", "Bearer", "Bearer ", "Bearer garbage", "Bearer rmd_unknown", "Basic bWFyY286eA==", "Bearer #{revoked}" ].each do |authorization|
      get "/api/v1/family", headers: { "Authorization" => authorization }.compact
      assert_response :unauthorized, "for #{authorization.inspect}"
      assert_equal "application/json", response.media_type
      assert_equal "unauthorized", error["code"]
      assert_nil data
    end
  end

  test "a web session does not open the API" do
    post user_session_path, params: { user: { email: users(:marco).email, password: "password123" } }
    get "/api/v1/family"
    assert_response :unauthorized
  end

  test "a read token is refused on every endpoint that is not a GET" do
    token = api_token(access: :read)
    writes = Rails.application.routes.routes.select do |route|
      route.defaults[:controller].to_s.start_with?("api/v1/") && route.verb.present? && route.verb != "GET"
    end
    assert_operator writes.size, :>, 20

    writes.each do |route|
      path = route.path.spec.to_s.delete_suffix("(.:format)").delete_prefix("/api/v1").gsub(/:\w+/, "1")
      api(route.verb.downcase, path, token: token)
      assert_response :forbidden, "#{route.verb} #{path}"
      assert_equal "read_only_token", error["code"]
    end

    api(:get, "/family", token: token)
    assert_response :success
  end

  test "a user without a family gets 403" do
    loner = User.create!(email: "loner@test.com", password: "password123")
    api(:get, "/me", token: api_token(loner))
    assert_response :forbidden
    assert_equal "no_family", error["code"]
  end

  test "using a token records when it was last used" do
    token = api_token
    api(:get, "/family", token: token)
    assert_in_delta Time.current, ApiToken.authenticate(token).last_used_at, 5
  end

  test "neither the token nor its header reaches the log" do
    log = StringIO.new
    logger = Logger.new(log)
    Rails.logger.broadcast_to(logger)
    token = api_token

    api(:post, "/members", params: { name: "Giulia", token: token }, token: token)

    assert_response :created
    assert_includes log.string, "Api::V1::MembersController#create"
    assert_not_includes log.string, token
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  # --- malformed requests ---

  test "malformed JSON answers 400 and changes nothing" do
    assert_no_difference -> { FamilyMember.count } do
      post "/api/v1/members", params: "{\"name\": ",
        headers: { "Authorization" => "Bearer #{api_token}", "Content-Type" => "application/json", "Idempotency-Key" => "bad" }
    end
    assert_response :bad_request
    assert_equal "invalid_json", error["code"]
  end

  test "an unknown path answers 404 in the API's error shape" do
    [ :get, :post, :delete ].each do |method|
      api(method, "/no/such/thing")
      assert_response :not_found
      assert_equal "not_found", error["code"]
    end
  end

  test "older clients get the same answer for endpoints that no longer exist" do
    [ "/ask", "/ask/choice", "/scans/#{scan_sessions(:pending_scan).id}/retry" ].each do |path|
      api(:post, path, params: { text: "hello" })
      assert_response :not_found, path
      assert_equal "not_found", error["code"]
    end
  end

  # --- rate limit ---

  test "the 121st request in a minute is refused, for that token only" do
    token = api_token
    120.times { api(:get, "/family", token: token) }
    assert_response :success

    api(:get, "/family", token: token)
    assert_response :too_many_requests
    assert_equal "rate_limited", error["code"]
    assert_equal "60", response.headers["Retry-After"]

    api(:get, "/family", token: api_token)
    assert_response :success

    travel 61.seconds
    api(:get, "/family", token: token)
    assert_response :success
  end

  # --- pagination ---

  test "lists carry pagination meta" do
    families(:rossi).family_members.create!(name: "Zoe")

    api(:get, "/members", params: { per_page: 2 })
    assert_equal({ "page" => 1, "per_page" => 2, "pages" => 2, "total" => 3 }, meta)
    assert_equal %w[Marco Sofia], names

    api(:get, "/members", params: { per_page: 2, page: 2 })
    assert_equal 2, meta["page"]
    assert_equal %w[Zoe], names
  end

  test "out-of-range pagination is clamped, not an error" do
    { nil => 50, "0" => 1, "-3" => 1, "9999" => 200, "abc" => 1 }.each do |given, used|
      api(:get, "/members", params: { per_page: given }.compact)
      assert_response :success
      assert_equal used, meta["per_page"], "per_page=#{given.inspect}"
    end

    [ "0", "-1", "abc" ].each do |page|
      api(:get, "/members", params: { page: page })
      assert_equal 1, meta["page"], "page=#{page}"
      assert_equal %w[Marco Sofia], names
    end

    api(:get, "/members", params: { page: [ "1" ], per_page: { a: "1" } })
    assert_response :success
  end

  test "a page beyond the end is empty" do
    api(:get, "/members", params: { page: 7 })
    assert_response :success
    assert_equal [], data
    assert_equal({ "page" => 7, "per_page" => 50, "pages" => 1, "total" => 2 }, meta)

    api(:get, "/members", params: { page: "9" * 40 })
    assert_response :success
    assert_equal [], data
  end

  # --- idempotency ---

  test "repeating a POST with the same key replays the first answer" do
    add_member("Giulia", key: "k1")
    assert_response :created
    assert_nil response.headers["Idempotency-Replayed"]
    first = response.body

    assert_no_difference -> { FamilyMember.count } do
      add_member("Giulia", key: "k1")
    end
    assert_response :created
    assert_equal "true", response.headers["Idempotency-Replayed"]
    assert_equal first, response.body
    assert_equal "application/json", response.media_type
  end

  test "without a key, or with another one, a repeated POST acts again" do
    assert_difference -> { FamilyMember.count }, 4 do
      2.times { add_member("Giulia") }
      add_member("Giulia", key: "k1")
      add_member("Giulia", key: "k2")
    end
  end

  test "a key reused with a different body answers 422" do
    add_member("Giulia", key: "k1")
    assert_no_difference -> { FamilyMember.count } do
      add_member("Anna", key: "k1")
    end
    assert_response :unprocessable_entity
    assert_equal "idempotency_key_reused", error["code"]
  end

  test "a key whose first request is unfinished answers 409 until the claim expires" do
    Rails.cache = DyingStore.new
    add_member("Giulia", key: "k1")
    assert_response :created

    add_member("Giulia", key: "k1")
    assert_response :conflict
    assert_equal "request_in_progress", error["code"]

    travel 6.minutes
    add_member("Giulia", key: "k1")
    assert_response :created
  end

  test "a failed request can be retried with the same key" do
    add_member("", key: "k1")
    assert_response :unprocessable_entity

    assert_difference -> { FamilyMember.count }, 1 do
      add_member("Giulia", key: "k1")
    end
    assert_response :created
    assert_nil response.headers["Idempotency-Replayed"]
  end

  test "the same key sent with two tokens does not collide" do
    assert_difference -> { FamilyMember.count }, 2 do
      add_member("Giulia", key: "k1", token: api_token)
      add_member("Giulia", key: "k1", token: api_token(users(:luigi)))
    end
    assert_response :created
    assert families(:bianchi).family_members.exists?(name: "Giulia")
  end

  test "requests are served when the cache is unavailable" do
    refusing = ActiveSupport::Cache::NullStore.new
    refusing.define_singleton_method(:write) { |*, **| false } # what Solid Cache returns when its write fails
    raising = ActiveSupport::Cache::NullStore.new
    [ :write, :read, :delete, :increment ].each do |operation|
      raising.define_singleton_method(operation) { |*, **| raise "cache down" }
    end

    [ ActiveSupport::Cache::NullStore.new, refusing, raising ].each do |store|
      Rails.cache = store
      assert_difference -> { FamilyMember.count }, 1 do
        add_member("Giulia", key: "k1")
      end
      assert_response :created
    end
  end

  private

  def add_member(name, key: nil, token: nil)
    api(:post, "/members", params: { name: name }, token: token, headers: { "Idempotency-Key" => key }.compact)
  end

  def meta = response.parsed_body["meta"]
  def names = data.map { |member| member["name"] }
end
