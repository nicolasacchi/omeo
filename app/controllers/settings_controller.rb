class SettingsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!

  helper_method :telegram_bot_username

  def show
    @family = current_family
    @family_members = current_family.family_members.order(:name)
    @users = current_family.users
    @pending_invites = current_family.family_invites.pending.order(:created_at)
  end

  def update
    @family = current_family
    # Wrapped in a transaction so a rejected locale (e.g. tampered select
    # value outside en/it) doesn't leave the family half-updated.
    saved = ActiveRecord::Base.transaction do
      raise ActiveRecord::Rollback unless @family.update(family_params) && current_user.update(user_params)
      true
    end

    if saved
      redirect_to settings_path, notice: t("flash.settings.updated")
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
    redirect_to settings_path, notice: t("flash.settings.telegram_token_generated")
  end

  def unlink_telegram
    current_user.unlink_telegram!
    redirect_to settings_path, notice: t("flash.settings.telegram_unlinked")
  end

  private

  def telegram_bot_username
    ENV["TELEGRAM_BOT_USERNAME"].to_s.strip.delete_prefix("@").presence
  end

  def family_params
    params.require(:family).permit(:name, :low_stock_threshold_percent)
  end

  # The language selector lives inside the family-settings form but updates
  # the current *user* (locale is per-user, not per-family). No `user` param
  # is sent by the other forms on this page (members/telegram/invites), so
  # this returns an empty (no-op) permitted hash for those submissions.
  def user_params
    return {} unless params[:user]
    params.require(:user).permit(:locale)
  end
end
