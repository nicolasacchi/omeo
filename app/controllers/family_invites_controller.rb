class FamilyInvitesController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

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
      redirect_to settings_path, notice: "Invitation sent to #{email}."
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
