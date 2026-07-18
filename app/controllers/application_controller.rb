class ApplicationController < ActionController::Base
  allow_browser versions: :modern
  stale_when_importmap_changes

  include Tenantable
  include Pagy::Backend

  protected

  def after_sign_in_path_for(resource)
    token = session[:pending_invite_token]
    if token.present?
      session.delete(:pending_invite_token)
      accept_family_invite_path(token)
    else
      super
    end
  end

  def after_sign_up_path_for(resource)
    after_sign_in_path_for(resource)
  end
end
