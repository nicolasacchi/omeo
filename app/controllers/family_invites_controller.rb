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
      redirect_to new_user_registration_path, notice: "Sign up with #{@invite.email} to accept this invitation."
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
      redirect_to root_path, alert: "Invalid or expired invitation."
      return
    end

    if current_user.family.present?
      redirect_to root_path, alert: "You are already in a family."
      return
    end

    unless invite.matches_email?(current_user.email)
      redirect_to root_path, alert: "This invitation is for a different email address."
      return
    end

    FamilyInvite.transaction do
      current_user.update!(family: invite.family)
      invite.destroy!
    end

    session.delete(:pending_invite_token)
    redirect_to root_path, notice: "Welcome to #{invite.family.name}!"
  end

  def create
    email = params[:family_invite][:email]&.strip&.downcase

    if email == current_user.email.downcase
      redirect_to settings_path, alert: "You can't invite yourself."
      return
    end

    if current_family.users.where("LOWER(email) = ?", email).exists?
      redirect_to settings_path, alert: "#{email} is already in your family."
      return
    end

    invite = current_family.family_invites.build(email: email, invited_by: current_user)

    if invite.save
      redirect_to settings_path, notice: "Invitation sent to #{email}. Share this link: #{accept_family_invite_url(invite.token)}"
    else
      redirect_to settings_path, alert: invite.errors.full_messages.join(", ")
    end
  end

  def destroy
    invite = current_family.family_invites.find(params[:id])
    invite.destroy
    redirect_to settings_path, notice: "Invitation cancelled."
  end
end
