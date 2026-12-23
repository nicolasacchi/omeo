module Api
  module V1
    # What an agent reads first: who it is, what it can call, what is going on.
    class MetaController < BaseController
      VERSION = "1"
      PATH_PREFIX = "/api/v1"
      DEFAULT_ACTIVITY_LIMIT = 50
      MAX_ACTIVITY_LIMIT = 200

      # One line per action; methods and paths come from the routes.
      DESCRIPTIONS = {
        "meta#index" => "API name, version and this list of endpoints",
        "meta#me" => "The token's user and family, with counts of what needs attention",
        "meta#activity" => "Recent family activity, newest first (?limit=)",
        "families#show" => "The family and its low-stock threshold",
        "families#update" => "Change the family's name or low-stock threshold",
        "members#index" => "List family members",
        "members#show" => "Show a family member",
        "members#create" => "Add a family member",
        "members#update" => "Rename a family member",
        "members#destroy" => "Remove a family member; their prescriptions stay",
        "remedies#index" => "List and search the inventory",
        "remedies#show" => "Show a remedy",
        "remedies#create" => "Add a remedy to the inventory",
        "remedies#update" => "Edit a remedy; to change its stock prefer an adjustment",
        "remedies#destroy" => "Delete a remedy without prescriptions or adjustments",
        "remedies#finish" => "The last tube is empty and will not be bought again; the history stays",
        "adjustments#index" => "Stock changes of a remedy, newest first",
        "adjustments#create" => "Correct a remedy's stock, leaving an audit trail",
        "tubes#create" => "Add newly bought tubes to a remedy",
        "restocks#index" => "Shopping list: remedies running low or requested",
        "restocks#update" => "Put a remedy on the shopping list",
        "restocks#destroy" => "Take a remedy's request off the shopping list",
        "dictionary#index" => "Look up canonical remedy names (?q=)",
        "prescriptions#index" => "List prescriptions, newest first",
        "prescriptions#show" => "Show a prescription with its reminders",
        "prescriptions#create" => "Prescribe a remedy; deducts the whole course from the stock",
        "prescriptions#update" => "Edit an active prescription; the stock is reconciled",
        "prescriptions#cancel" => "Cancel a prescription and return its unused granules",
        "doses#index" => "Doses recorded for a prescription",
        "doses#create" => "Record a dose as taken or skipped",
        "doses#destroy" => "Remove a dose recorded by mistake; the reminder it answered is open again",
        "reminders#index" => "Reminders of a day (?date=, ?open=true)",
        "reminders#outcome" => "Answer a reminder: taken or skipped",
        "reminders#snooze" => "Deliver a reminder again later",
        "scans#index" => "List scans, newest first",
        "scans#show" => "Show a scan with its items",
        "scans#create" => "Create a scan from a photo or a list of tubes",
        "scan_images#show" => "The scan's photo as JPEG; zoom in with ?region=X,Y,W,H, turn it with ?rotate=",
        "scans#retry" => "Run the app's vision model again on a failed or empty scan",
        "scans#confirm" => "Merge a reviewed scan's clear items into the inventory (adds granules)",
        "scans#cancel" => "Discard a scan",
        "scan_items#create" => "Add items to a scan under review, or unclear tubes to a confirmed one",
        "scan_items#update" => "Correct an item of a scan under review",
        "scan_items#destroy" => "Remove an item from a scan under review, or an unclear tube from a confirmed one",
        "scan_items#identify" => "Complete an unclear tube; in a confirmed scan this adds it to the inventory",
        "unclear_tubes#index" => "Tubes whose label could not be read, waiting to be identified",
        "ask#create" => "Let the app's own LLM interpret plain language",
        "ask#choice" => "Execute a choice offered by /ask"
      }.freeze

      ACTIVITY_RECORD_TYPES = {
        prescription_created: "prescription",
        prescription_cancelled: "prescription",
        inventory_adjustment: "remedy",
        scan_session: "scan"
      }.freeze

      def index
        render_data({ name: "Remedium", version: VERSION, endpoints: endpoints })
      end

      def me
        render_data({
          user: { id: current_user.id, email: current_user.email, locale: current_user.locale },
          family: family_json,
          token: { name: current_token.name, access: current_token.access },
          reminder_channels: Reminder.channels_for(current_user),
          counts: counts
        })
      end

      def activity
        limit = params.fetch(:limit, DEFAULT_ACTIVITY_LIMIT).to_s.to_i.clamp(1, MAX_ACTIVITY_LIMIT)
        events = ActivityFeed.recent(current_family, limit: limit)
        render_data I18n.with_locale(current_user.locale) { events.map { |event| event_json(event) } }
      end

      def not_found
        render_error :not_found, "not_found", "Unknown endpoint. GET /api/v1/ lists them all."
      end

      private

      def endpoints
        Rails.application.routes.routes.filter_map do |route|
          controller = route.defaults[:controller].to_s
          next unless controller.start_with?("api/v1/")

          action = "#{controller.delete_prefix("api/v1/")}##{route.defaults[:action]}"
          next if action == "meta#not_found" || route.verb == undocumented_verb(action)

          path = route.path.spec.to_s.delete_suffix("(.:format)").delete_prefix(PATH_PREFIX)
          { method: route.verb, path: path.presence || "/", description: DESCRIPTIONS[action] }
        end
      end

      # Rails routes every update as both PATCH and PUT; doc/api.md names one.
      def undocumented_verb(action)
        action == "restocks#update" ? "PATCH" : "PUT"
      end

      def counts
        remedies = current_family.remedies
        threshold = current_family.low_stock_threshold_percent
        {
          remedies: remedies.count,
          low_stock: remedies.low_stock(threshold).count,
          to_restock: remedies.to_restock(threshold).count,
          expiring: remedies.expiring_within(Remedy::EXPIRY_WARNING).count,
          active_prescriptions: current_family.prescriptions.active.count,
          scans_to_review: current_family.scan_sessions.pending_review.count,
          unclear_tubes: ScanItem.to_identify(current_family).count,
          doses_open_today: doses_open_today,
          reminders_undelivered: Reminder.undelivered.where(prescriptions: { family_id: current_family.id }).count
        }
      end

      def doses_open_today
        Reminder.joins(:prescription).where.missing(:dose_event)
          .where(prescriptions: { family_id: current_family.id })
          .where.not(prescriptions: { status: :cancelled })
          .where(scheduled_at: Time.current.all_day)
          .count
      end

      def event_json(event)
        record = event[:record]
        {
          kind: event[:kind],
          at: event[:at].iso8601,
          description: ApplicationController.helpers.activity_description(event),
          record: {
            type: ACTIVITY_RECORD_TYPES.fetch(event[:kind]),
            id: event[:kind] == :inventory_adjustment ? record.remedy_id : record.id
          }
        }
      end
    end
  end
end
