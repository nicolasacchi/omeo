class ScanItem < ApplicationRecord
  belongs_to :scan_session

  validates :remedy_name, presence: true

  # An unsaved item for a normalized reading (Vision::Tube#to_h), whoever read
  # the label: our vision model or an API caller.
  def self.from_reading(reading, estimated_granules: nil)
    new(
      remedy_name: RemedyNormalizer.normalize(reading[:remedy_name]) || reading[:remedy_name],
      potency: reading[:potency],
      scale: reading[:scale],
      brand: reading[:brand],
      tube_type: reading[:tube_type],
      confidence: reading[:confidence],
      estimated_granules: estimated_granules
    ).tap(&:auto_fill_granules!)
  end

  # Applies a caller's corrections, normalized like a new reading; fields that
  # aren't given stay as they are. Potency and scale are read together because
  # either one can carry both ("200K").
  def correct!(changes)
    fields = changes.keys & Vision::Tube::FIELDS
    fields |= Vision::Tube::DILUTION_FIELDS if fields.intersect?(Vision::Tube::DILUTION_FIELDS)

    tube = Vision::Tube.new(attributes.slice(*Vision::Tube::FIELDS).merge(changes.slice(*fields)))
    tube.errors.slice(*fields).each { |field, message| errors.add(field, message) }
    raise ActiveRecord::RecordInvalid, self if errors.any?

    corrected_item = self.class.from_reading(tube.to_h, estimated_granules: tube.estimated_granules)
    update!(corrected_item.attributes.slice(*fields).merge("corrected" => true))
  end

  def low_confidence?
    confidence.present? && confidence < 0.8
  end

  def auto_fill_granules!
    self.estimated_granules ||= BrandDefault.estimate_granules(brand, tube_type.presence || "granules")
  end
end
