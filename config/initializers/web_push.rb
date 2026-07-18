# Web Push (VAPID) configuration for browser dose-reminder notifications.
#
# VAPID keys let this app authenticate itself to push services (FCM, Mozilla
# autopush, etc.) without a per-subscriber shared secret. They are optional:
# most deployments (dev, test, and any self-host that hasn't provisioned
# them yet) simply won't have web push available, and the app must boot and
# run fine without it -- callers check WebPushConfig.configured? and no-op
# the whole channel when it's false (PushSubscriptionsController#vapid_public_key,
# CheckRemindersJob's push fan-out, and the settings page's feature-detected UI).
Rails.application.config.x.vapid.public_key  = ENV["VAPID_PUBLIC_KEY"].presence
Rails.application.config.x.vapid.private_key = ENV["VAPID_PRIVATE_KEY"].presence
Rails.application.config.x.vapid.subject     = ENV["VAPID_SUBJECT"].presence || "mailto:support@remedium.app"

module WebPushConfig
  def self.configured?
    Rails.configuration.x.vapid.public_key.present? && Rails.configuration.x.vapid.private_key.present?
  end

  def self.public_key
    Rails.configuration.x.vapid.public_key
  end

  # Options hash in the shape WebPush.payload_send expects for its `vapid:` kwarg.
  def self.vapid_options
    {
      subject: Rails.configuration.x.vapid.subject,
      public_key: Rails.configuration.x.vapid.public_key,
      private_key: Rails.configuration.x.vapid.private_key
    }
  end
end
