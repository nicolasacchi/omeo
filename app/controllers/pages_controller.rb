class PagesController < ApplicationController
  skip_before_action :set_current_family

  def home
    redirect_to authenticated_root_path if user_signed_in?
  end
end
