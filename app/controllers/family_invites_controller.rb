class FamilyInvitesController < ApplicationController
  before_action :authenticate_user!, only: [ :create, :destroy, :accept ]
  before_action :require_family!, only: [ :create, :destroy ]
  skip_before_action :set_current_family, only: [ :show, :accept ]

  def show
    @invite = FamilyInvite.pending.find_by(token: params[:token])
    unless @invite
      render :invalid, status: :not_found
      return
    end

    unless user_signed_in?
      session[:pending_invite_token] = @invite.token
      redirect_to new_user_registration_path, notice: t("flash.family_invites.signup_prompt", email: @invite.email)
      return
    end

    if current_user.family.present?
      @already_in_family = true
      return
    end

    unless @invite.matches_email?(current_user.email)
      @email_mismatch = true
      nil
    end
  end

  def accept
    invite = FamilyInvite.pending.find_by(token: params[:token])
    unless invite
      redirect_to root_path, alert: t("flash.family_invites.invalid")
      return
    end

    if current_user.family.present?
      redirect_to root_path, alert: t("flash.family_invites.already_in_family")
      return
    end

    unless invite.matches_email?(current_user.email)
      redirect_to root_path, alert: t("flash.family_invites.email_mismatch")
      return
    end

    FamilyInvite.transaction do
      current_user.update!(family: invite.family)
      invite.destroy!
    end

    session.delete(:pending_invite_token)
    redirect_to root_path, notice: t("flash.family_invites.welcome", family: invite.family.name)
  end

  def create
    # dig is nil-safe: a malformed POST without the family_invite key falls
    # through to the blank-email validation error rather than raising a 500.
    email = params.dig(:family_invite, :email)&.strip&.downcase

    if email == current_user.email.downcase
      redirect_to settings_path, alert: t("flash.family_invites.cannot_invite_self")
      return
    end

    if current_family.users.where("LOWER(email) = ?", email).exists?
      redirect_to settings_path, alert: t("flash.family_invites.already_member", email: email)
      return
    end

    invite = current_family.family_invites.build(email: email, invited_by: current_user)

    if invite.save
      FamilyInviteMailer.invite(invite).deliver_later if mail_deliverable?
      message = mail_deliverable? ? "sent_with_link" : "link_only"
      redirect_to settings_path, notice: t("flash.family_invites.#{message}", email: email, link: accept_family_invite_url(invite.token))
    else
      redirect_to settings_path, alert: invite.errors.full_messages.join(", ")
    end
  end

  def destroy
    invite = current_family.family_invites.find(params[:id])
    invite.destroy
    redirect_to settings_path, notice: t("flash.family_invites.cancelled")
  end
end
