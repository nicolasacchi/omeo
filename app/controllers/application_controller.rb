class ApplicationController < ActionController::Base
  allow_browser versions: :modern
  stale_when_importmap_changes

  include Tenantable
  include Pagy::Method

  # Resolves I18n.locale once per request (signed-in user's saved preference,
  # else the browser's Accept-Language, else config.i18n.default_locale) and
  # resets it afterwards via I18n.with_locale -- required since I18n.locale is
  # a thread-local and Puma reuses threads across requests/tenants. Pagy keeps
  # its own thread-local locale, so it is set on every request too.
  around_action :switch_locale

  helper_method :pending_invite, :sign_up_allowed?, :mail_deliverable?

  protected

  def after_sign_in_path_for(resource)
    token = session[:pending_invite_token]
    if token.present?
      session.delete(:pending_invite_token)
      accept_family_invite_path(token)
    else
      super
    end
  end

  def after_sign_up_path_for(resource)
    after_sign_in_path_for(resource)
  end

  private

  # Accounts are created by invitation. Only the first one of a new
  # installation, which nobody could invite, needs none.
  def sign_up_allowed?
    pending_invite.present? || User.none?
  end

  # False in production without SMTP_ADDRESS: then nothing may promise an e-mail.
  def mail_deliverable?
    ActionMailer::Base.perform_deliveries
  end

  # The invite whose link this visitor opened, while it is still valid.
  def pending_invite
    token = session[:pending_invite_token]
    FamilyInvite.pending.find_by(token: token) if token.present?
  end

  def switch_locale(&action)
    locale = resolve_locale
    Pagy::I18n.locale = locale
    I18n.with_locale(locale, &action)
  end

  # Pagy serves a page past the end (stale link, hand-edited URL) as an empty
  # one; the HTML lists show the last page instead.
  def paginate(scope)
    page, records = pagy(scope)
    page.in_range? ? [ page, records ] : pagy(scope, page: page.last, count: page.count)
  end

  def resolve_locale
    locale_from_user || locale_from_accept_language || I18n.default_locale
  end

  # `user_signed_in?`/`current_user` come from Devise's Warden mapping, which
  # is set up by middleware ahead of any controller callback, so this is safe
  # to call from an around_action regardless of filter registration order.
  def locale_from_user
    return nil unless user_signed_in?
    to_available_locale(current_user.locale)
  end

  def locale_from_accept_language
    header = request.headers["Accept-Language"]
    return nil if header.blank?

    # "it-IT,it;q=0.9,en-US;q=0.8,en;q=0.7" -> [["it-IT", 1.0], ["it", 0.9], ...]
    header.split(",").filter_map { |part|
      tag, q = part.strip.split(";q=")
      next if tag.blank?
      [ tag.strip, (q || "1").to_f ]
    }.sort_by { |(_, quality)| -quality }.each do |(tag, _)|
      locale = to_available_locale(tag.split("-").first)
      return locale if locale
    end

    nil
  end

  def to_available_locale(candidate)
    return nil if candidate.blank?
    candidate = candidate.to_s.downcase.to_sym
    candidate if I18n.available_locales.include?(candidate)
  end
end
