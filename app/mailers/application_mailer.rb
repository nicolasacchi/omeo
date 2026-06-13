class ApplicationMailer < ActionMailer::Base
  default from: ENV.fetch("MAILER_FROM", "Remedium <noreply@homeo.scc.im>")
  layout "mailer"
end
