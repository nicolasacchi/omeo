# A browser's Web Push (VAPID) subscription for one user's device/profile.
# `endpoint` is the push service URL the browser handed us via
# PushManager#subscribe and is globally unique -- a given browser can only
# ever be subscribed once per origin, so if a second family member re-uses
# the same browser to subscribe, PushSubscriptionsController#create upserts
# the existing row onto the new user rather than raising a uniqueness error.
class PushSubscription < ApplicationRecord
  belongs_to :user

  validates :endpoint, presence: true, uniqueness: true
  validates :p256dh_key, presence: true
  validates :auth_key, presence: true
end
