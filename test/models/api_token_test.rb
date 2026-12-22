require "test_helper"
require "rake"

class ApiTokenTest < ActiveSupport::TestCase
  test "issue! hands out the plaintext once and stores only its digest" do
    token = ApiToken.issue!(user: users(:marco), name: "Laptop")

    assert token.plaintext.start_with?("rmd_")
    assert token.read_access?
    assert_nil ApiToken.find(token.id).plaintext
    assert_not_includes ApiToken.find(token.id).attributes.values.join(" "), token.plaintext
    assert_not_includes token.inspect, token.plaintext
    assert_equal token, ApiToken.authenticate(token.plaintext)
  end

  test "authenticate refuses anything but a full plaintext token" do
    token = ApiToken.issue!(user: users(:marco), name: "Laptop")
    [ nil, "", "rmd_", token.token_digest, token.plaintext.chop, token.plaintext.delete_prefix("rmd_") ].each do |candidate|
      assert_nil ApiToken.authenticate(candidate), candidate.inspect
    end
  end

  test "usage is written at most every five minutes" do
    token = ApiToken.issue!(user: users(:marco), name: "Laptop")
    freeze_time
    token.touch_usage!
    first = token.last_used_at

    travel 4.minutes
    token.touch_usage!
    assert_equal first, token.reload.last_used_at

    travel 2.minutes
    token.touch_usage!
    assert_equal Time.current, token.reload.last_used_at
  end

  test "tokens disappear with their user" do
    token = ApiToken.issue!(user: users(:sofia), name: "Laptop")
    users(:sofia).destroy!
    assert_nil ApiToken.authenticate(token.plaintext)
  end

  test "rake api:token prints nothing but the token, read-only by default" do
    out, err = run_task("Marco@test.com ", "Laptop")
    token = ApiToken.authenticate(out.chomp)
    assert_equal [ users(:marco), "Laptop", "read" ], [ token.user, token.name, token.access ]
    assert_empty err

    out, = run_task("marco@test.com", "Agent", "write")
    assert ApiToken.authenticate(out.chomp).write_access?
  end

  test "rake api:token fails clearly on an unknown user, access or a missing name" do
    {
      [ "nobody@test.com", "Laptop" ] => /No user with email "nobody@test.com"/,
      [ "marco@test.com", "Laptop", "admin" ] => /Unknown access "admin"/,
      [ "marco@test.com" ] => /Name can't be blank/
    }.each do |arguments, message|
      assert_no_difference -> { ApiToken.count } do
        out, err = run_task(*arguments, exit_status: 1)
        assert_empty out
        assert_match message, err
      end
    end
  end

  private

  def run_task(*arguments, exit_status: nil)
    capture_io do
      Rake.with_application do |rake|
        load Rails.root.join("lib/tasks/api.rake")
        task = rake["api:token"]
        execute = -> { task.execute(Rake::TaskArguments.new(task.arg_names, arguments)) }
        exit_status ? assert_equal(exit_status, assert_raises(SystemExit, &execute).status) : execute.call
      end
    end
  end
end
