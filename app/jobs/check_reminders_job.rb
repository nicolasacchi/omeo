class CheckRemindersJob < ApplicationJob
  queue_as :default

  MAX_DELIVERY_ATTEMPTS = 5

  def perform
    Reminder.due.includes(prescription: [ :remedy, :family_member, { user: [ :family, :push_subscriptions ] } ]).find_each do |reminder|
      deliver_reminder(reminder)
    end
  end

  private

  # Claim the reminder up front (set delivered_at) so concurrent runs can't
  # double-send, then fan out across every channel the user currently has
  # available (Telegram, web push) -- see Reminder#deliverable?. A reminder
  # with NO available channel is left unclaimed (not even attempted): claiming
  # or bumping delivery_attempts on it would either silently drop it forever
  # (nothing to retry into) or burn through MAX_DELIVERY_ATTEMPTS before the
  # user ever links Telegram / subscribes to push. Leave it due so a later run
  # (after the user links/subscribes) can deliver it.
  #
  # If every channel that was actually attempted fails, RELEASE the claim and
  # bump delivery_attempts so the next 1-min run retries -- capped at
  # MAX_DELIVERY_ATTEMPTS. A reminder that succeeds on at least one channel
  # keeps its claim even if another channel failed: retrying would risk a
  # duplicate notification on the channel that already got through.
  def deliver_reminder(reminder)
    return unless reminder.deliverable?

    claimed = Reminder.where(id: reminder.id, delivered_at: nil).update_all(delivered_at: Time.current)
    return if claimed.zero?

    prescription = reminder.prescription
    user = prescription.user

    telegram_attempted = user.telegram_chat_id.present?
    telegram_ok = telegram_attempted ? deliver_telegram(prescription, user) : false

    push_attempted = reminder.push_deliverable?
    push_ok = push_attempted ? deliver_web_push(reminder, prescription, user) : false

    return if (telegram_attempted && telegram_ok) || (push_attempted && push_ok)

    attempts = reminder.delivery_attempts + 1
    if attempts < MAX_DELIVERY_ATTEMPTS
      Reminder.where(id: reminder.id).update_all(delivered_at: nil, delivery_attempts: attempts)
    else
      Reminder.where(id: reminder.id).update_all(delivery_attempts: attempts)
      Rails.logger.error("Reminder #{reminder.id} giving up after #{attempts} send attempts")
    end
  rescue => e
    Rails.logger.error("Reminder delivery failed for #{reminder.id}: #{e.class} #{e.message}")
  end

  def deliver_telegram(prescription, user)
    remedy = prescription.remedy
    member = prescription.family_member

    # Dynamic names are interpolated into a parse_mode=HTML message; escape them
    # so a < > & in a member or remedy name can't break tag balance (which makes
    # Telegram reject the whole send and silently drop the dose reminder).
    text = "💊 Time for "
    text += "#{TelegramNotifier.escape_html(member.name)}'s " if member
    text += "#{TelegramNotifier.escape_html(remedy.display_name)} — #{prescription.granules_per_dose} granules"

    TelegramNotifier.send_message(chat_id: user.telegram_chat_id, text: text)
  end

  # Sends to every subscription the user has (a browser push endpoint is
  # per-device, so a user may have several). Returns true if at least one
  # delivery succeeded. A subscription the push service reports as gone
  # (404/410 -- WebPush::InvalidSubscription / ExpiredSubscription) is deleted
  # so future runs stop wasting a delivery attempt on a dead endpoint.
  def deliver_web_push(reminder, prescription, user)
    remedy = prescription.remedy
    member = prescription.family_member

    body = String.new("Time for ")
    body << "#{member.name}'s " if member
    body << "#{remedy.display_name} — #{prescription.granules_per_dose} granules"
    payload = { title: "Remedium", body: body }.to_json

    # Plain #each (not #find_each, which always re-queries in batches) so this
    # reuses the push_subscriptions preloaded by #perform's includes instead
    # of issuing another query per reminder -- a user's subscription count is
    # a handful of devices at most, batching buys nothing here.
    delivered = false
    user.push_subscriptions.each do |subscription|
      begin
        WebPush.payload_send(
          message: payload,
          endpoint: subscription.endpoint,
          p256dh: subscription.p256dh_key,
          auth: subscription.auth_key,
          vapid: WebPushConfig.vapid_options
        )
        delivered = true
      rescue WebPush::ExpiredSubscription, WebPush::InvalidSubscription
        subscription.destroy
      rescue => e
        Rails.logger.error("Web push delivery failed for reminder #{reminder.id} subscription #{subscription.id}: #{e.class} #{e.message}")
      end
    end
    delivered
  end
end
