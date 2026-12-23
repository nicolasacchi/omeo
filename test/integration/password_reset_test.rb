require "test_helper"
require "rake"

class PasswordResetTest < ActionDispatch::IntegrationTest
  test "with mail, the sign-in page leads to a form that sends a reset link" do
    get new_user_session_path
    assert_select "a[href=?]", new_user_password_path

    get new_user_password_path
    assert_response :success
    assert_emails 1 do
      post user_password_path, params: { user: { email: users(:marco).email } }
    end
  end

  test "without mail, the sign-in page says whom to ask and no reset e-mail is promised" do
    ActionMailer::Base.perform_deliveries = false

    get new_user_session_path
    assert_select "a[href=?]", new_user_password_path, count: 0
    assert_select "p", text: I18n.t("devise_views.links.ask_for_reset_link")

    get new_user_password_path
    assert_redirected_to new_user_session_path

    post user_password_path, params: { user: { email: users(:marco).email } }
    assert_redirected_to new_user_session_path
    assert_nil users(:marco).reload.reset_password_token
  ensure
    ActionMailer::Base.perform_deliveries = true
  end

  test "the link from account:reset_link sets a new password and lifts the lock" do
    users(:marco).lock_access!
    out, err = run_task("Marco@test.com ")
    assert_empty err
    link = URI(out.chomp)
    assert_equal "example.com", link.host

    get link.request_uri
    assert_response :success
    put user_password_path, params: { user: {
      reset_password_token: Rack::Utils.parse_query(link.query)["reset_password_token"],
      password: "new-password", password_confirmation: "new-password"
    } }
    get remedies_path
    assert_response :success

    phone = open_session
    phone.post user_session_path, params: { user: { email: "marco@test.com", password: "new-password" } }
    phone.get remedies_path
    phone.assert_response :success
  end

  test "account:reset_link fails clearly on an unknown email" do
    out, err = run_task("nobody@test.com", exit_status: 1)
    assert_empty out
    assert_match 'No user with email "nobody@test.com"', err
  end

  private

  def run_task(email, exit_status: nil)
    capture_io do
      Rake.with_application do |rake|
        load Rails.root.join("lib/tasks/account.rake")
        task = rake["account:reset_link"]
        execute = -> { task.execute(Rake::TaskArguments.new(task.arg_names, [ email ])) }
        exit_status ? assert_equal(exit_status, assert_raises(SystemExit, &execute).status) : execute.call
      end
    end
  end
end
