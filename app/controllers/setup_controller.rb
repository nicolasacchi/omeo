class SetupController < ApplicationController
  before_action :authenticate_user!

  def new
    redirect_to root_path if current_user.family.present?
    @invite = FamilyInvite.pending.find_by(email: current_user.email.downcase)
    @family = Family.new
  end

  def create
    if params[:accept_invite].present?
      invite = FamilyInvite.pending.find_by!(email: current_user.email.downcase)
      current_user.update!(family: invite.family)
      invite.destroy!
      redirect_to root_path, notice: "Welcome to #{invite.family.name}!"
    else
      family = Family.create!(name: params[:family_name])
      current_user.update!(family: family)
      redirect_to root_path, notice: "Welcome to #{family.name}!"
    end
  end
end
