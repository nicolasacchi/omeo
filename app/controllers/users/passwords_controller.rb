module Users
  class PasswordsController < Devise::PasswordsController
    # Without mail the sign-in page says who can create a reset link. The link
    # itself (#edit, #update) always works.
    before_action :require_mail, only: [ :new, :create ]

    private

    def require_mail
      redirect_to new_user_session_path unless mail_deliverable?
    end

    # The usual reason for a reset is a password guessed wrong until the account
    # was locked, and the new one must work on every device.
    def unlockable?(_user) = true
  end
end
