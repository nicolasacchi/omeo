require "test_helper"

class ApiTokensControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
    get settings_url # a 404 raised on the very first request would drop the test sign-in
  end

  test "settings leads to a handoff for a new agent, and to a new one for each it has" do
    token = ApiToken.issue!(user: users(:marco), name: "Laptop")
    get settings_url

    assert_select "#api_access a[href='#{new_api_token_path}']", text: "Create a handoff"
    assert_select "##{dom_id(token)} a[href='#{edit_api_token_path(token)}']", text: "New handoff"
  end

  test "the form makes the person choose the access" do
    get new_api_token_url

    assert_select "form[data-turbo=false]" do
      assert_select "input[type=radio][name='api_token[access]'][required]", count: 2
      assert_select "input[type=radio][checked]", count: 0
      assert_select "input[type=password][name='api_token[current_password]']:not([value])"
    end
  end

  test "create shows the handoff with a working token, once" do
    assert_difference -> { users(:marco).api_tokens.count }, 1 do
      create_token(name: "Laptop", access: "write")
    end

    assert_response :created
    assert_equal "no-store", response.headers["Cache-Control"]
    token = ApiToken.authenticate(shown_token)
    assert_equal [ users(:marco), "Laptop", "write" ], [ token.user, token.name, token.access ]
    assert_equal shown_token, css_select("#issued_api_token code").first.text
    assert_select "#handoff[data-turbo-temporary]"

    plaintext = shown_token
    assert_empty flash.to_h
    assert_not_includes session.to_h.to_s, plaintext
    assert_not_includes response.headers.to_h.to_s, plaintext

    [ settings_url, edit_api_token_url(token) ].each do |url|
      get url
      assert_response :success
      assert_not_includes response.body, plaintext
      assert_not_includes response.body, token.token_digest
    end
  end

  test "the handoff has every command the agent needs, in both languages" do
    %w[en it].each do |locale|
      users(:marco).update!(locale: locale)
      with_cli_release("0123456789ab") { create_token(name: "Muse", access: "write") }

      [
        "curl -fsSL http://www.example.com/cli/install.sh | sh", "remedium login --url http://www.example.com",
        "REMEDIUM_URL=http://www.example.com", "REMEDIUM_TOKEN", "remedium status", "remedium guide --skill",
        "would_add", "http://www.example.com/api/v1", "GET /me", "Idempotency-Key"
      ].each { |text| assert_includes handoff, text, locale }
      assert_no_match(/\n{3}|[ \t]$|[^\n]\n## |^## .*\n[^\n]/, handoff, "blank lines, #{locale}")
    end
  end

  test "a reading agent is not told how to write" do
    %w[en it].each do |locale|
      users(:marco).update!(locale: locale)
      create_token(name: "Muse", access: "read")

      assert_includes handoff, "GET /me"
      assert_no_match(/would_add|Idempotency-Key|PATCH/, handoff, locale)
    end
  end

  test "without a build of the command the handoff doesn't offer one" do
    with_cli_release(nil) { create_token(name: "Muse") }

    assert_response :created
    assert_not_includes handoff, "install.sh"
    assert_includes handoff, "bin/build-cli"
  end

  test "a name is text, on the page and in the handoff" do
    name = "</textarea><script>alert(1)</script>"
    create_token(name: name)

    assert_response :created
    assert_includes handoff, name
    assert_not_includes response.body, "<script>alert(1)"
  end

  test "a new handoff for an agent replaces its token" do
    token = ApiToken.issue!(user: users(:marco), name: "Laptop")
    token.touch_usage!
    get edit_api_token_url(token)
    assert_select "input[name='api_token[name]'][value=Laptop]"
    assert_select "input[type=radio][value=read][checked]"

    assert_no_difference -> { ApiToken.count } do
      renew_token(token, name: "Muse", access: "write")
    end

    assert_response :created
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_nil ApiToken.authenticate(token.plaintext)
    renewed = ApiToken.authenticate(shown_token)
    assert_equal [ token.id, "Muse", "write", nil ], [ renewed.id, renewed.name, renewed.access, renewed.last_used_at ]
  end

  test "a refused renewal leaves the token as it was" do
    token = ApiToken.issue!(user: users(:marco), name: "Laptop")

    renew_token(token, name: "Muse", access: "write", current_password: "wrong")
    assert_response :unprocessable_entity
    assert_select "li", text: "The current password is wrong."
    renew_token(token, name: " ", access: "write")
    assert_response :unprocessable_entity
    assert_select "li", text: "Name can't be blank"

    kept = ApiToken.authenticate(token.plaintext)
    assert_equal [ "Laptop", "read" ], [ kept.name, kept.access ]
    assert_select "#handoff", count: 0
  end

  test "neither the token nor the password reaches the log" do
    log = StringIO.new
    logger = Logger.new(log)
    Rails.logger.broadcast_to(logger)

    create_token(name: "Laptop")

    assert_includes log.string, "ApiTokensController#create"
    assert_not_includes log.string, shown_token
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
      assert_select "li", text: "The current password is wrong."
      assert_select "input[name='api_token[name]'][value=Laptop]"
      assert_select "#handoff", count: 0
    end
    assert_equal 3, users(:marco).reload.failed_attempts
  end

  test "a locked account cannot create a token, not even with the right password" do
    users(:marco).lock_access!

    assert_no_difference -> { ApiToken.count } do
      create_token(name: "Laptop")
    end

    assert_response :unprocessable_entity
    assert_select "li", text: "Too many wrong passwords. Try again in 15 minutes."
  end

  test "a token needs a name" do
    assert_no_difference -> { ApiToken.count } do
      create_token(name: " ")
    end
    assert_response :unprocessable_entity
    assert_select "li", text: "Name can't be blank"
    assert_select "#handoff", count: 0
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

  test "nobody sees, renews or revokes another user's token, not even in the same family" do
    [ users(:sofia), users(:luigi) ].each do |other|
      token = ApiToken.issue!(user: other, name: "Private of #{other.email}")
      get settings_url
      assert_not_includes response.body, token.name

      get edit_api_token_url(token)
      assert_response :not_found
      renew_token(token, name: "Mine", access: "write")
      assert_response :not_found
      delete api_token_url(token)
      assert_response :not_found
      assert ApiToken.authenticate(token.plaintext)
    end
  end

  test "signed-out visitors cannot create tokens" do
    sign_out users(:marco)
    get new_api_token_url
    assert_redirected_to new_user_session_url
    assert_no_difference -> { ApiToken.count } do
      create_token(name: "Laptop")
    end
    assert_redirected_to new_user_session_url
  end

  test "renders in Italian" do
    users(:marco).update!(locale: "it")
    create_token(name: "Portatile")

    assert_response :created
    assert_select "h1", text: "Handoff per \"Portatile\""
    assert_match(/capire le richieste e leggere le foto è compito tuo/, handoff)

    create_token(name: "Portatile", current_password: "wrong")
    assert_select "li", text: "La password attuale non è corretta."
  end

  private

  def with_cli_release(version)
    original = CliRelease.current
    CliRelease.current = version && Struct.new(:version).new(version)
    yield
  ensure
    CliRelease.current = original
  end

  def create_token(**fields)
    post api_tokens_url, params: token_params(**fields)
  end

  def renew_token(token, **fields)
    patch api_token_url(token), params: token_params(**fields)
  end

  def token_params(name:, access: "read", current_password: "password123")
    { api_token: { name: name, access: access, current_password: current_password }.compact }
  end

  # A browser drops the line break after the opening tag, the parser keeps it.
  def handoff = css_select("#handoff_text").first.text.delete_prefix("\n")

  def shown_token = handoff[/^rmd_\S+$/]

  def dom_id(record) = ActionView::RecordIdentifier.dom_id(record)
end
