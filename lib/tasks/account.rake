namespace :account do
  desc "Print a link to set a new password, valid once and for 6 hours: bin/rails \"account:reset_link[email]\""
  task :reset_link, [ :email ] => :environment do |_task, args|
    user = User.find_by(email: args[:email].to_s.strip.downcase)
    abort "No user with email #{args[:email].inspect}." unless user

    puts Rails.application.routes.url_helpers.edit_user_password_url(
      reset_password_token: user.issue_password_reset_token!, **ActionMailer::Base.default_url_options
    )
  end
end
