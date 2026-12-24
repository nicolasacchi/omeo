require "test_helper"

class ApiTokensControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
    get settings_url # a 404 raised on the very first request would drop the test sign-in
  end

  test "settings offers a read-only token by default" do
    assert_select "#api_access form[data-turbo=false]" do
      assert_select "select[name='api_token[access]'] option[selected]", text: "Read only"
      assert_select "input[type=password][name='api_token[current_password]']"
    end
    assert_select "#issued_api_token", count: 0
  end

  test "settings explains how to connect an agent, with the installer only if this app has one" do
    { "0123456789ab" => [ "curl -fsSL http://www.example.com/cli/install.sh | sh" ], nil => [] }.each do |version, install|
      with_cli_release(version) { get settings_url }
      assert_equal [ *install, "remedium login --url http://www.example.com", "remedium guide" ],
        css_select("#connect_agent code").map(&:text)
    end
  end

  test "create shows a working token once, with the login command" do
    assert_difference -> { users(:marco).api_tokens.count }, 1 do
      create_token(name: "Laptop", access: "write")
    end

    assert_response :created
    assert_equal "no-store", response.headers["Cache-Control"]
    plaintext = css_select("#issued_api_token code").first.text
    token = ApiToken.authenticate(plaintext)
    assert_equal [ users(:marco), "Laptop", "write" ], [ token.user, token.name, token.access ]
    assert_select "#issued_api_token[data-turbo-temporary] code", text: "remedium login --url http://www.example.com"
    assert_select "##{dom_id(token)}", text: /Laptop\s+Read and write/
    assert_select "input[name='api_token[name]'][value]", count: 0

    assert_empty flash.to_h
    assert_not_includes session.to_h.to_s, plaintext
    assert_not_includes response.headers.to_h.to_s, plaintext

    get settings_url
    assert_select "##{dom_id(token)}"
    assert_select "#issued_api_token", count: 0
    assert_not_includes response.body, plaintext
    assert_not_includes response.body, token.token_digest
  end

  test "neither the token nor the password reaches the log" do
    log = StringIO.new
    logger = Logger.new(log)
    Rails.logger.broadcast_to(logger)

    create_token(name: "Laptop")

    assert_includes log.string, "ApiTokensController#create"
    assert_not_includes log.string, css_select("#issued_api_token code").first.text
    assert_not_includes log.string, "password123"
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  test "an unexpected access gives the lesser one" do
    [ nil, "", "admin", "1" ].each do |access|
      create_token(name: "Laptop", access: access)
      assert_response :created
      assert_equal "read", users(:marco).api_tokens.order(:id).last.access
    end
  end

  test "a wrong or missing password creates nothing and counts towards the account lock" do
    [ "wrong", "", nil ].each do |password|
      assert_no_difference -> { ApiToken.count } do
        create_token(name: "Laptop", current_password: password)
      end
      assert_response :unprocessable_entity
      assert_select "#api_access li", text: "The current password is wrong."
      assert_select "input[name='api_token[name]'][value=Laptop]"
      assert_select "#issued_api_token", count: 0
    end
    assert_equal 3, users(:marco).reload.failed_attempts
  end

  test "a locked account cannot create a token, not even with the right password" do
    users(:marco).lock_access!

    assert_no_difference -> { ApiToken.count } do
      create_token(name: "Laptop")
    end

    assert_response :unprocessable_entity
    assert_select "#api_access li", text: "Too many wrong passwords. Try again in 15 minutes."
  end

  test "a token needs a name" do
    assert_no_difference -> { ApiToken.count } do
      create_token(name: " ")
    end
    assert_response :unprocessable_entity
    assert_select "#api_access li", text: "Name can't be blank"
    assert_select "#issued_api_token", count: 0
  end

  test "revoke stops the token from working" do
    token = ApiToken.issue!(user: users(:marco), name: "Laptop")
    get settings_url
    assert_select "##{dom_id(token)} form[data-turbo-confirm], ##{dom_id(token)} button[data-turbo-confirm]"

    delete api_token_url(token)

    assert_redirected_to settings_path
    assert_equal "API token revoked.", flash[:notice]
    assert_nil ApiToken.authenticate(token.plaintext)
  end

  test "nobody sees or revokes another user's token, not even in the same family" do
    [ users(:sofia), users(:luigi) ].each do |other|
      token = ApiToken.issue!(user: other, name: "Private of #{other.email}")
      get settings_url
      assert_not_includes response.body, token.name

      delete api_token_url(token)
      assert_response :not_found
      assert ApiToken.exists?(token.id)
    end
  end

  test "signed-out visitors cannot create tokens" do
    sign_out users(:marco)
    assert_no_difference -> { ApiToken.count } do
      create_token(name: "Laptop")
    end
    assert_redirected_to new_user_session_url
  end

  test "renders in Italian" do
    users(:marco).update!(locale: "it")
    create_token(name: "Portatile")

    assert_response :created
    assert_select "#api_access h2", text: "Accesso API"
    assert_select "#issued_api_token p", text: "Token \"Portatile\" creato. Copialo adesso: non verrà più mostrato."
    assert_select "#api_access span", text: "Sola lettura"
    assert_select "#api_access button", text: "Revoca"

    create_token(name: "Portatile", current_password: "wrong")
    assert_select "#api_access li", text: "La password attuale non è corretta."
  end

  private

  def with_cli_release(version)
    original = CliRelease.current
    CliRelease.current = version && Struct.new(:version).new(version)
    yield
  ensure
    CliRelease.current = original
  end

  def create_token(name:, access: "read", current_password: "password123")
    post api_tokens_url, params: { api_token: { name: name, access: access, current_password: current_password }.compact }
  end

  def dom_id(record) = ActionView::RecordIdentifier.dom_id(record)
end
