namespace :api do
  desc "Print a new API token: bin/rails \"api:token[email,name,write]\" (access: read by default)"
  task :token, [ :email, :name, :access ] => :environment do |_task, args|
    access = args[:access].presence || "read"
    abort "Unknown access #{access.inspect}: use read or write." unless ApiToken.accesses.key?(access)

    user = User.find_by(email: args[:email].to_s.strip.downcase)
    abort "No user with email #{args[:email].inspect}." unless user

    begin
      puts ApiToken.issue!(user: user, name: args[:name], access: access).plaintext
    rescue ActiveRecord::RecordInvalid => error
      abort error.message
    end
  end
end
