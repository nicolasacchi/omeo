class CheckRemindersJob < ApplicationJob
  queue_as :default

  MAX_DELIVERY_ATTEMPTS = 5

  def perform
    # A dose can be answered on the web before its reminder goes out (or while it
    # is snoozed); reminding anyway would invite a double dose.
    Reminder.due.where.missing(:dose_event)
      .includes(prescription: [ :remedy, :family_member, { user: [ :family, :push_subscriptions ] } ]).find_each do |reminder|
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
    telegram_ok = telegram_attempted ? deliver_telegram(reminder, prescription, user) : false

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

  def deliver_telegram(reminder, prescription, user)
    # The names in the text come from users and the message is sent with
    # parse_mode=HTML: escape them, or a stray < > & makes Telegram reject the
    # whole send and silently drops the dose reminder.
    TelegramNotifier.send_message(
      chat_id: user.telegram_chat_id,
      text: "💊 #{TelegramNotifier.escape_html(reminder_text(prescription, user.locale))}",
      reply_markup: Telegram::Keyboards.dose(reminder, locale: user.locale)
    )
  end

  def reminder_text(prescription, locale)
    args = { locale: locale, raise: true, remedy: prescription.remedy.display_name, count: prescription.granules_per_dose }
    member = prescription.family_member
    return I18n.t("telegram.delivery.dose_reminder", **args) unless member

    I18n.t("telegram.delivery.dose_reminder_for_member", member: member.name, **args)
  end

  # Sends to every subscription the user has (a browser push endpoint is
  # per-device, so a user may have several). Returns true if at least one
  # delivery succeeded. A subscription the push service reports as gone
  # (404/410 -- WebPush::InvalidSubscription / ExpiredSubscription) is deleted
  # so future runs stop wasting a delivery attempt on a dead endpoint.
  def deliver_web_push(reminder, prescription, user)
    payload = {
      title: I18n.t("telegram.delivery.dose_reminder_title", locale: user.locale, raise: true),
      body: reminder_text(prescription, user.locale),
      data: { url: Rails.application.routes.url_helpers.prescription_path(prescription) }
    }.to_json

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
