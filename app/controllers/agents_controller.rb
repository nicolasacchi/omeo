require "shellwords"

# What an external agent can read before it has a token. Not an
# ApplicationController: nothing here knows a user, a family or a session.
class AgentsController < ActionController::Base
  def index
    render formats: [ :text ]
  end

  # The script downloads from the address it was requested at, so that an agent
  # needs access to one host only. In production config.hosts refuses a forged
  # one; it must not reach anybody else through a cache either.
  def install
    no_store
    @release = CliRelease.current
    return render plain: "This server offers no build of the remedium command.\n", status: :not_found unless @release

    @base_url = Shellwords.escape(request.base_url)
    render formats: [ :text ], content_type: "text/x-shellscript"
  end
end
