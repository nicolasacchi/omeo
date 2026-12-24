# The tokens of the person's agents, listed in Settings -> API access. Creating
# or renewing one answers with the handoff for the agent itself: the plaintext
# token exists only in that response, so it cannot travel through a redirect.
class ApiTokensController < ApplicationController
  before_action :authenticate_user!
  before_action :require_family!
  before_action :set_api_token, only: [ :edit, :update, :destroy ]

  def new
    @api_token = ApiToken.new(access: nil) # the person has to choose
  end

  def create
    @api_token = ApiToken.new(user: current_user)
    issue_handoff(:new)
  end

  def edit
  end

  # The lost text can't be shown again, so the agent gets a new token under its
  # old name, and the previous one stops working.
  def update
    issue_handoff(:edit)
  end

  def destroy
    @api_token.destroy!
    redirect_to settings_path, notice: t("flash.api_tokens.revoked")
  end

  private

  def set_api_token
    @api_token = current_user.api_tokens.find(params[:id])
  end

  def issue_handoff(form)
    @api_token.assign_attributes(name: token_params[:name], access: requested_access)

    if current_password_confirmed?
      @api_token.generate!
      no_store
      render :handoff, status: :created
    else
      @api_token.errors.add(:base, t("api_tokens.form.#{current_user.access_locked? ? "locked" : "wrong_password"}"))
      render form, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordInvalid
    render form, status: :unprocessable_entity
  end

  def token_params
    params.expect(api_token: [ :name, :access, :current_password ])
  end

  # Anything unexpected gets the lesser access.
  def requested_access
    token_params[:access].presence_in(ApiToken.accesses.keys) || "read"
  end

  # Wrong answers count towards Devise's account lock, as on the sign-in page:
  # a stolen session must not become a way to guess the password.
  def current_password_confirmed?
    current_user.valid_for_authentication? { current_user.valid_password?(token_params[:current_password].to_s) }
  end
end
