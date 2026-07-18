class PushSubscriptionsController < ApplicationController
  before_action :authenticate_user!

  # Upsert by endpoint: a browser can call pushManager.subscribe() again for
  # an endpoint it already holds (e.g. after the service worker re-registers,
  # or a page reload re-runs the Stimulus controller's connect()) -- update
  # the existing row's keys/user rather than raising a uniqueness error or
  # leaving a stale duplicate behind. Re-subscribing from a different signed-in
  # user on the same browser/device intentionally reassigns the subscription
  # to that user: only one browser profile can hold a given push endpoint at
  # a time, so it can only ever deliver to whoever most recently claimed it.
  def create
    subscription = PushSubscription.find_or_initialize_by(endpoint: subscription_params[:endpoint])
    subscription.assign_attributes(
      user: current_user,
      p256dh_key: subscription_params.dig(:keys, :p256dh),
      auth_key: subscription_params.dig(:keys, :auth),
      user_agent: subscription_params[:user_agent].to_s.presence&.first(255)
    )

    if subscription.save
      render json: { id: subscription.id }, status: :created
    else
      render json: { errors: subscription.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # Accepts either the numeric id (path) or the endpoint (query param).
  # The endpoint can't travel in the :id path segment: it contains `/`
  # characters, and Rails' default segment constraint doesn't accept a
  # literal or percent-encoded slash there (this route is not ours to
  # relax -- see config/routes.rb). The JS unsubscribe flow always has the
  # browser-reported endpoint on hand, so it sends that as a query param;
  # server-rendered UI that already knows the DB id can just use the path.
  # Scoped to current_user either way so one family member can never drop
  # another's subscription.
  def destroy
    scope = current_user.push_subscriptions
    subscription = scope.find_by(id: params[:id]) if params[:id].to_s.match?(/\A\d+\z/)
    subscription ||= scope.find_by(endpoint: params[:endpoint]) if params[:endpoint].present?
    subscription&.destroy
    head :no_content
  end

  # No inventory/family data here, just the server's VAPID public key so the
  # browser can call pushManager.subscribe({ applicationServerKey: ... }).
  # Still behind authenticate_user! like the rest of this controller (no
  # reason to expose it to signed-out requests). 404 when web push isn't
  # configured -- the JS treats that as "unavailable" and keeps the
  # Notifications section's subscribe UI hidden.
  def vapid_public_key
    if WebPushConfig.configured?
      render json: { public_key: WebPushConfig.public_key }
    else
      head :not_found
    end
  end

  private

  def subscription_params
    params.permit(:endpoint, :user_agent, keys: [ :p256dh, :auth ])
  end
end
