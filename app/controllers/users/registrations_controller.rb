module Users
  # Only #destroy is overridden. Devise's default already works correctly
  # with our data-safety model: User#destroy triggers has_many :prescriptions
  # / :inventory_adjustments, dependent: :nullify (see app/models/user.rb),
  # so self-deleting only removes the User row -- prescriptions, their
  # reminders, and the adjustment audit trail created by this user stay with
  # the family, just with a nil creator. The only thing we change here is the
  # flash copy: Devise's default "cancelled" message doesn't mention that, so
  # we swap in our own (config/locales/account.en.yml) to keep the message
  # accurate about what actually happens to shared family data.
  class RegistrationsController < Devise::RegistrationsController
    def destroy
      resource.destroy
      Devise.sign_out_all_scopes ? sign_out : sign_out(resource_name)
      set_flash_message!(:notice, :destroyed, scope: "account.registrations")
      yield resource if block_given?
      respond_with_navigational(resource) do
        redirect_to after_sign_out_path_for(resource_name), status: Devise.responder.redirect_status
      end
    end
  end
end
