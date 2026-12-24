# Formatting helpers for the merged activity feed (DashboardController#index
# preview + #activity full list) so the two views share one source of truth
# for icon/description/link-target per event kind instead of duplicating a
# case statement in each template.
module DashboardHelper
  ACTIVITY_ICONS = {
    prescription_created: :document_text,
    prescription_cancelled: :x_mark,
    inventory_adjustment: :adjustments,
    scan_session: :camera
  }.freeze

  def activity_icon(event, css_class: "w-5 h-5")
    icon(ACTIVITY_ICONS.fetch(event[:kind], :clock), css_class: css_class)
  end

  def activity_description(event)
    record = event[:record]
    case event[:kind]
    when :prescription_created
      prescription_created_description(record)
    when :prescription_cancelled
      prescription_cancelled_description(record)
    when :inventory_adjustment
      inventory_adjustment_description(record)
    when :scan_session
      scan_session_description(record)
    end
  end

  # Named activity_event_path (not activity_path) to avoid colliding with the
  # `get "activity", to: "dashboard#activity"` route helper of the same name.
  def activity_event_path(event)
    record = event[:record]
    case event[:kind]
    when :prescription_created, :prescription_cancelled
      prescription_path(record)
    when :inventory_adjustment
      remedy_path(record.remedy)
    when :scan_session
      scan_session_path(record)
    end
  end

  # Who wrote a record, and through which API token if not in person:
  # "marco@example.com via Muse".
  def recorded_by(record)
    user = record.user&.email || t("account.deleted_user_label")
    record.via ? "#{user} #{t("via.label", name: record.via)}" : user
  end

  private

  def prescription_created_description(rx)
    actor = recorded_by(rx)
    if rx.family_member
      t("dashboard.activity_items.prescription_created_for", remedy: rx.remedy.display_name, member: rx.family_member.name, user: actor)
    else
      t("dashboard.activity_items.prescription_created", remedy: rx.remedy.display_name, user: actor)
    end
  end

  def prescription_cancelled_description(rx)
    if rx.family_member
      t("dashboard.activity_items.prescription_cancelled_for", remedy: rx.remedy.display_name, member: rx.family_member.name)
    else
      t("dashboard.activity_items.prescription_cancelled", remedy: rx.remedy.display_name)
    end
  end

  def inventory_adjustment_description(adj)
    t("dashboard.activity_items.inventory_adjustment",
      remedy: adj.remedy.display_name, count: adj.delta.abs, delta: adj.signed_delta, type: adj.type_label, user: recorded_by(adj))
  end

  def scan_session_description(scan)
    t("dashboard.activity_items.scan_session",
      user: recorded_by(scan), status: t("dashboard.scan_statuses.#{scan.status}"))
  end
end
