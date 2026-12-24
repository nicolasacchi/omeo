module Api
  # What there is in a family and what waits for somebody, for GET /me. Agents
  # read it first and often, so it takes a fixed number of queries whatever the
  # size of the inventory, and never opens a photo.
  class FamilyOverview
    # The counts tell how many there are in all.
    MAX_ENTRIES = 10

    def initialize(family)
      @family = family
    end

    def counts
      remedies = @family.remedies
      {
        remedies: remedies.count,
        low_stock: remedies.low_stock(@family.low_stock_threshold_percent).count,
        to_restock: to_restock.count,
        expiring: expiring.count,
        active_prescriptions: @family.prescriptions.active.count,
        photos_to_read: photos_to_read.count,
        scans_to_review: @family.scan_sessions.to_review.count,
        unclear_tubes: unclear_tubes.count,
        doses_open_today: open_doses.count,
        reminders_undelivered: Reminder.undelivered.where(prescriptions: { family_id: @family.id }).count
      }
    end

    # The first entries of each kind, the one to deal with first on top.
    def attention
      {
        photos_to_read: photos_to_read.order(created_at: :desc, id: :desc).limit(MAX_ENTRIES).map { |scan| photo_json(scan) },
        scans_to_review: scans_to_review_json,
        unclear_tubes: unclear_tubes.order("scan_sessions.created_at DESC, scan_sessions.id DESC, scan_items.id")
          .limit(MAX_ENTRIES).map { |item| unclear_tube_json(item) },
        open_doses: open_doses.preload(prescription: [ :remedy, :family_member ]).order(:scheduled_at, :id)
          .limit(MAX_ENTRIES).map { |reminder| open_dose_json(reminder) },
        to_restock: to_restock.by_fill.order(:name, :id).limit(MAX_ENTRIES).map do |remedy|
          { remedy_id: remedy.id, display_name: remedy.display_name, remaining_granules: remedy.remaining_granules }
        end,
        expiring: expiring.order(:expires_on, :name, :id).limit(MAX_ENTRIES).map do |remedy|
          { remedy_id: remedy.id, display_name: remedy.display_name, expires_on: remedy.expires_on.iso8601 }
        end
      }
    end

    private

    def to_restock = @family.remedies.to_restock(@family.low_stock_threshold_percent)
    def expiring = @family.remedies.expiring_within(Remedy::EXPIRY_WARNING)
    def photos_to_read = @family.scan_sessions.to_read
    def unclear_tubes = ScanItem.to_identify(@family)

    # Today's doses nobody has recorded yet, due by now or later.
    def open_doses
      Reminder.joins(:prescription).where.missing(:dose_event)
        .where(prescriptions: { family_id: @family.id })
        .where.not(prescriptions: { status: :cancelled })
        .where(scheduled_at: Time.current.all_day)
    end

    def photo_json(scan)
      { scan_id: scan.id, source: scan.source, created_at: scan.created_at.iso8601 }
    end

    def scans_to_review_json
      inventory = ScanSession.inventory_keys(@family)
      @family.scan_sessions.to_review.preload(:scan_items).order(created_at: :desc, id: :desc).limit(MAX_ENTRIES).map do |scan|
        {
          scan_id: scan.id,
          item_count: scan.scan_items.size,
          known_count: scan.known_items(inventory).size,
          unclear_count: scan.unclear_items.size,
          created_at: scan.created_at.iso8601
        }
      end
    end

    def unclear_tube_json(item)
      {
        scan_id: item.scan_session_id,
        item_id: item.id,
        remedy_name: item.remedy_name,
        potency: item.potency,
        scale: item.scale,
        brand: item.brand,
        note: item.note
      }
    end

    def open_dose_json(reminder)
      prescription = reminder.prescription
      {
        reminder_id: reminder.id,
        prescription_id: prescription.id,
        remedy: prescription.remedy.display_name,
        member: prescription.family_member&.name,
        granules: prescription.granules_per_dose,
        scheduled_at: reminder.scheduled_at.iso8601
      }
    end
  end
end
