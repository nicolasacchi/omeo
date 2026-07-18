# Sends the "you've been invited to join a family" email. Triggered from
# FamilyInvitesController#create via deliver_later; the on-screen flash link
# remains the reliable fallback if email delivery is unconfigured/fails in a
# given deployment (see config/environments/*.rb for SMTP settings).
class FamilyInviteMailer < ApplicationMailer
  def invite(invite)
    @invite = invite
    @family = invite.family
    @inviter = invite.invited_by
    @accept_url = accept_family_invite_url(invite.token)

    mail(
      to: invite.email,
      subject: t("family_invite_mailer.invite.subject", family: @family.name)
    )
  end
end
