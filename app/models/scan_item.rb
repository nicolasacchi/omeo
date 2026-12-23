class ScanItem < ApplicationRecord
  class NotUnclear < StandardError
    def initialize(message = "The tube is not unclear.") = super
  end

  READING_FIELDS = [ *Vision::Tube::FIELDS, "unclear", "note" ].freeze
  IDENTIFYING_FIELDS = (Vision::Tube::FIELDS - [ "confidence" ]).freeze

  belongs_to :scan_session

  normalizes :potency, :scale, :note, with: ->(value) { value.strip.presence }

  validates :remedy_name, presence: true
  validates :note, length: { maximum: Vision::Tube::MAX_NOTE_LENGTH }

  before_save :settle_unclear

  # The family's tubes somebody still has to read.
  scope :to_identify, ->(family) {
    where(unclear: true).joins(:scan_session)
      .merge(ScanSession.for_family(family).where(status: ScanSession::IDENTIFIABLE_STATUSES))
  }

  # An unsaved item for a normalized reading (Vision::Tube#to_h), whoever read
  # the label: our vision model or an API caller. An unclear name stays as
  # written: matching a fragment would turn it into some other remedy.
  def self.from_reading(reading, estimated_granules: nil)
    name = reading[:remedy_name]
    new(
      remedy_name: (RemedyNormalizer.normalize(name) unless reading[:unclear]) || name,
      potency: reading[:potency],
      scale: reading[:scale],
      brand: reading[:brand],
      tube_type: reading[:tube_type],
      confidence: reading[:confidence],
      unclear: reading[:unclear] || false,
      note: reading[:note],
      estimated_granules: estimated_granules
    ).tap(&:auto_fill_granules!)
  end

  # Counts as a change even when the value stays the same, so settle_unclear can
  # tell a flag that was given from one that was left alone.
  def unclear=(value)
    super
    unclear_will_change!
  end

  # Applies a caller's corrections (string keys), normalized like a new reading;
  # fields that aren't given stay as they are. Potency and scale are read
  # together because either one can carry both ("200K").
  def correct!(changes)
    fields = given_fields(changes, READING_FIELDS)
    reading = attributes.slice(*READING_FIELDS).merge(changes.slice(*fields))
    # Unless told otherwise, only what is still missing keeps it unclear.
    reading["unclear"] = false if incomplete? && !changes.key?("unclear")

    tube = Vision::Tube.new(reading)
    save_reading!(tube, fields, tube.errors(partial: true).slice(*fields))
  end

  # Completes an unclear tube. In a confirmed scan it is merged right away and
  # the remedy returned; before that the confirm will merge it. Claimed by
  # compare-and-swap like ScanSession#confirm_and_merge!: of two concurrent
  # calls only one adds the tube.
  def identify!(changes)
    remedy = nil
    scan_session.while_reviewable!(or_confirmed: true) do
      reload
      raise NotUnclear unless self.class.where(id: id, unclear: true).update_all(unclear: false) == 1

      fields = given_fields(changes, IDENTIFYING_FIELDS)
      tube = Vision::Tube.new(attributes.slice(*READING_FIELDS).merge(changes.slice(*fields), "unclear" => false))
      problems = tube.errors
      # The stock must not depend on what a fragment like "Natrum" happens to match.
      unless fields.include?("remedy_name") || RemedyDictionary.identifies?(remedy_name)
        problems["remedy_name"] ||= "was only partly readable: send the full name"
      end
      save_reading!(tube, fields, problems)
      if scan_session.confirmed?
        remedy = InventoryMerger.new(scan_session.family, user: scan_session.user).merge_scan_items([ self ]).first
      end
    end
    remedy
  end

  # Takes the tube out of a scan under review, or an unclear one out of a
  # confirmed scan: the clear tubes of that are already in the stock.
  def remove!
    scan_session.while_reviewable!(or_confirmed: true) do
      reload
      raise ScanSession::NotReviewable if scan_session.confirmed? && !unclear?

      destroy!
    end
  end

  def low_confidence?
    confidence.present? && confidence < 0.8
  end

  # Worth comparing with the photo before the rest.
  def doubtful? = unclear? || low_confidence?

  def auto_fill_granules!
    self.estimated_granules ||= BrandDefault.estimate_granules(brand, tube_type.presence || "granules")
  end

  private

  def given_fields(changes, allowed)
    fields = changes.keys & allowed
    fields.intersect?(Vision::Tube::DILUTION_FIELDS) ? fields | Vision::Tube::DILUTION_FIELDS : fields
  end

  def save_reading!(tube, fields, problems)
    problems.each { |field, message| errors.add(field, message) }
    raise ActiveRecord::RecordInvalid, self if problems.any?

    fields |= [ "unclear" ]
    # The name was kept as written while unclear; now it is normalized.
    fields |= [ "remedy_name" ] if unclear? && !tube.unclear?
    corrected_item = self.class.from_reading(tube.to_h, estimated_granules: tube.estimated_granules)
    update!(corrected_item.attributes.slice(*fields).merge("corrected" => true))
  end

  # A tube without a readable name, potency or scale is always unclear.
  # Completing it clears the flag, unless the same change sets the flag itself.
  def settle_unclear
    if incomplete?
      self[:unclear] = true
    elsif !unclear_changed? && incomplete?(in_database: true)
      self[:unclear] = false
    end
  end

  def incomplete?(in_database: false)
    name, potency, scale = %w[remedy_name potency scale].map do |field|
      in_database ? attribute_in_database(field) : self[field]
    end
    Vision::Tube.missing?(name, potency, scale)
  end
end
