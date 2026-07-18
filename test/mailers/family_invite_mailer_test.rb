require "test_helper"

class FamilyInviteMailerTest < ActionMailer::TestCase
  setup do
    @rossi = families(:rossi)
    @marco = users(:marco)
    @invite = @rossi.family_invites.create!(email: "invitee@test.com", invited_by: @marco)
  end

  test "invite email includes recipient, subject, and the accept link/token in both parts" do
    mail = FamilyInviteMailer.invite(@invite)

    assert_equal [ "invitee@test.com" ], mail.to
    assert_equal "You've been invited to join #{@rossi.name} on Remedium", mail.subject

    accept_url = Rails.application.routes.url_helpers.accept_family_invite_url(@invite.token, host: "example.com")

    html_body = mail.html_part.body.to_s
    text_body = mail.text_part.body.to_s

    assert_includes html_body, accept_url
    assert_includes html_body, @invite.token
    assert_includes html_body, @marco.email
    assert_includes html_body, @rossi.name

    assert_includes text_body, accept_url
    assert_includes text_body, @invite.token
  end
end
