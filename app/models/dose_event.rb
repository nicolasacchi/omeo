# Audit trail of individual doses a family member actually took (or skipped)
# against a Prescription's schedule -- the source data behind adherence
# tracking (Prescription#adherence_percent etc). Recorded on the web, with the
# buttons under a Telegram reminder, or through the API.
class DoseEvent < ApplicationRecord
  include RecordedVia

  belongs_to :prescription
  belongs_to :family
  belongs_to :reminder, optional: true
  belongs_to :user, optional: true

  enum :status, { taken: 0, skipped: 1 }
  enum :source, { web: 0, telegram: 1, api: 2 }

  validates :recorded_at, presence: true

  before_validation :set_recorded_at
  # An answer that is corrected belongs to whoever corrected it, like its user
  # and source.
  before_update { self.via = Current.via }
  # The dose of the plan may change later; this one was taken as it was then.
  before_validation(on: :create) { self.granules ||= prescription&.granules_per_dose }

  scope :for_family, ->(family) { where(family: family) }
  scope :recent, -> { order(recorded_at: :desc) }

  private

  def set_recorded_at
    self.recorded_at ||= Time.current
  end
end
