module Tenantable
  extend ActiveSupport::Concern

  included do
    before_action :set_current_family
    helper_method :current_family
  end

  private

  def current_family
    Current.family
  end

  def set_current_family
    Current.family = current_user&.family
  end

  def require_family!
    redirect_to setup_path, alert: "Please create or join a family first." unless current_family
  end
end
