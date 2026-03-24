class SettingsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def show
    @family = current_family
    @family_members = current_family.family_members.order(:name)
    @users = current_family.users
  end

  def update
    @family = current_family
    if @family.update(family_params)
      redirect_to settings_path, notice: "Settings updated."
    else
      @family_members = current_family.family_members.order(:name)
      @users = current_family.users
      render :show, status: :unprocessable_entity
    end
  end

  def generate_telegram_token
    token = current_user.generate_telegram_link_token!
    redirect_to settings_path, notice: "Your Telegram link token: #{token}"
  end

  private

  def family_params
    params.require(:family).permit(:name, :low_stock_threshold_percent)
  end
end
