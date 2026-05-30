class SetupController < ApplicationController
  before_action :authenticate_user!
  before_action :redirect_if_in_family, only: [ :new, :create ]

  def new
    @family = Family.new
    @pending_invite_token = session[:pending_invite_token]
  end

  def create
    family = Family.create!(name: params[:family_name])
    current_user.update!(family: family)
    redirect_to root_path, notice: t("flash.setup.welcome", family: family.name)
  end

  private

  # A user already in a family must not create/switch to a new one (which would
  # silently abandon their shared family data).
  def redirect_if_in_family
    redirect_to root_path, alert: t("flash.setup.already_in_family") if current_user.family.present?
  end
end
