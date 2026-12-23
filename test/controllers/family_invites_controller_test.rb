require "test_helper"

class FamilyInvitesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @rossi = families(:rossi)
    @marco = users(:marco)
    @invite = @rossi.family_invites.create!(email: "invitee@test.com", invited_by: @marco)
  end

  test "show without token returns not found" do
    get "/invites/does-not-exist"
    assert_response :not_found
  end

  test "show with unauth user saves token in session and redirects to sign up" do
    get accept_family_invite_path(@invite.token)
    assert_redirected_to new_user_registration_path
    assert_equal @invite.token, session[:pending_invite_token]
  end

  test "accept rejects user whose email does not match the invite" do
    # Marco (marco@test.com) tries to claim invite for invitee@test.com — should fail
    # even though marco already has a family. The email-mismatch path is what we care about.
    other = User.create!(email: "impostor@test.com", password: "password123")
    sign_in other
    post do_accept_family_invite_path(@invite.token)
    assert_redirected_to root_path
    other.reload
    assert_nil other.family_id
    assert FamilyInvite.exists?(@invite.id), "invite should NOT have been consumed"
  end

  test "accept with matching email attaches user to family" do
    new_user = User.create!(email: "invitee@test.com", password: "password123")
    sign_in new_user
    post do_accept_family_invite_path(@invite.token)
    assert_redirected_to root_path
    new_user.reload
    assert_equal @rossi, new_user.family
    refute FamilyInvite.exists?(@invite.id)
  end

  test "accept rejects when user already in a family" do
    other_family_user = User.create!(email: "invitee@test.com", password: "password123", family: families(:bianchi))
    sign_in other_family_user
    post do_accept_family_invite_path(@invite.token)
    assert_redirected_to root_path
    other_family_user.reload
    assert_equal families(:bianchi), other_family_user.family
    assert FamilyInvite.exists?(@invite.id)
  end

  test "accept ignores expired invites" do
    @invite.update_columns(expires_at: 1.day.ago)
    new_user = User.create!(email: "invitee@test.com", password: "password123")
    sign_in new_user
    post do_accept_family_invite_path(@invite.token)
    assert_redirected_to root_path
    new_user.reload
    assert_nil new_user.family_id
  end

  test "create sends the invite email and keeps the accept link in the flash" do
    sign_in @marco

    assert_emails 1 do
      post family_invites_path, params: { family_invite: { email: "friend@test.com" } }
    end

    assert_redirected_to settings_path

    invite = FamilyInvite.find_by!(email: "friend@test.com")

    mail = ActionMailer::Base.deliveries.last
    assert_equal [ "friend@test.com" ], mail.to

    assert_match invite.token, flash[:notice]
  end

  test "create promises no email when none can be sent" do
    sign_in @marco
    ActionMailer::Base.perform_deliveries = false

    post family_invites_path, params: { family_invite: { email: "friend@test.com" } }

    link = accept_family_invite_url(FamilyInvite.find_by!(email: "friend@test.com").token)
    assert_equal "Invitation created for friend@test.com. Share this link: #{link}", flash[:notice]
  ensure
    ActionMailer::Base.perform_deliveries = true
  end
end
