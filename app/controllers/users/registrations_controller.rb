module Users
  # Sign-up is by invitation (see ApplicationController#sign_up_allowed?) and
  # an invite opens one account only: the invited address.
  #
  # #destroy changes only its flash. Devise's default already works correctly
  # with our data-safety model: User#destroy triggers has_many :prescriptions
  # / :inventory_adjustments, dependent: :nullify (see app/models/user.rb),
  # so self-deleting only removes the User row -- prescriptions, their
  # reminders, and the adjustment audit trail created by this user stay with
  # the family, just with a nil creator. The only thing we change here is the
  # flash copy: Devise's default "cancelled" message doesn't mention that, so
  # we swap in our own (config/locales/account.en.yml) to keep the message
  # accurate about what actually happens to shared family data.
  class RegistrationsController < Devise::RegistrationsController
    before_action :require_invite, only: [ :new, :create ]

    def new
      super { |user| user.email = pending_invite.email if pending_invite }
    end

    def destroy
      resource.destroy
      Devise.sign_out_all_scopes ? sign_out : sign_out(resource_name)
      set_flash_message!(:notice, :destroyed, scope: "account.registrations")
      yield resource if block_given?
      respond_with_navigational(resource) do
        redirect_to after_sign_out_path_for(resource_name), status: Devise.responder.redirect_status
      end
    end

    protected

    def sign_up_params
      invite = pending_invite
      invite ? super.merge(email: invite.email) : super
    end

    private

    def require_invite
      redirect_to new_user_session_path, alert: t("account.registrations.invite_only") unless sign_up_allowed?
    end
  end
end
