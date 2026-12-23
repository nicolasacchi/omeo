# Settings -> API access. Inherits from SettingsController because #create
# answers with the settings page itself: the plaintext token exists only in that
# response, so it cannot travel through a redirect.
class ApiTokensController < SettingsController
  def create
    @api_token = ApiToken.new(user: current_user, name: token_params[:name], access: requested_access)

    if current_password_confirmed?
      @api_token.generate!
      no_store
      render_settings :created
    else
      @api_token.errors.add(:base, t("settings.api_access.#{current_user.access_locked? ? "locked" : "wrong_password"}"))
      render_settings :unprocessable_entity
    end
  rescue ActiveRecord::RecordInvalid
    render_settings :unprocessable_entity
  end

  def destroy
    current_user.api_tokens.find(params[:id]).destroy!
    redirect_to settings_path, notice: t("flash.api_tokens.revoked")
  end

  private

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

  def render_settings(status)
    show
    render "settings/show", status: status
  end
end
