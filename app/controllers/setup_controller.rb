class SetupController < ApplicationController
  before_action :authenticate_user!

  def new
    redirect_to root_path if current_user.family.present?
    @family = Family.new
  end

  def create
    family = Family.create!(name: params[:family_name])
    current_user.update!(family: family)
    redirect_to root_path, notice: "Welcome to #{family.name}!"
  end
end
