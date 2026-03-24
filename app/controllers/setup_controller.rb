class SetupController < ApplicationController
  before_action :authenticate_user!

  def new
    redirect_to root_path if current_user.family.present?
    @family = Family.new
  end

  def create
    if params[:join_family_id].present?
      family = Family.find(params[:join_family_id])
      current_user.update!(family: family)
    else
      family = Family.create!(name: params[:family_name])
      current_user.update!(family: family)
    end
    redirect_to root_path, notice: "Welcome to #{family.name}!"
  end
end
