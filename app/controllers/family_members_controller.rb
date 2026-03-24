class FamilyMembersController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def create
    @member = current_family.family_members.build(family_member_params)
    if @member.save
      redirect_to settings_path, notice: "#{@member.name} added."
    else
      redirect_to settings_path, alert: @member.errors.full_messages.join(", ")
    end
  end

  def destroy
    @member = current_family.family_members.find(params[:id])
    @member.destroy
    redirect_to settings_path, notice: "Member removed."
  end

  private

  def family_member_params
    params.require(:family_member).permit(:name)
  end
end
