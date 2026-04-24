class SettingsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  def show
    @family = current_family
    @family_members = current_family.family_members.order(:name)
    @users = current_family.users
    @pending_invites = current_family.family_invites.pending.order(:created_at)
  end

  def update
    @family = current_family
    if @family.update(family_params)
      redirect_to settings_path, notice: "Settings updated."
    else
      @family_members = current_family.family_members.order(:name)
      @users = current_family.users
      @pending_invites = current_family.family_invites.pending.order(:created_at)
      render :show, status: :unprocessable_entity
    end
  end

  def generate_telegram_token
    # Token is NOT put into the flash — it is displayed once in the settings
    # view by reading User#telegram_link_token directly, and cleared once the
    # user links their chat in the Telegram webhook controller.
    current_user.generate_telegram_link_token!
    redirect_to settings_path, notice: "Telegram link token generated. Send it to the bot to connect."
  end

  private

  def family_params
    params.require(:family).permit(:name, :low_stock_threshold_percent)
  end
end
