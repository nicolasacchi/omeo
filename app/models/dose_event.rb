# Audit trail of individual doses a family member actually took (or skipped)
# against a Prescription's schedule -- the source data behind adherence
# tracking (Prescription#adherence_percent etc). Created from the web
# ("Log dose" buttons on the prescription show page) or from the Telegram
# bot (Telegram::AiRouter#dispatch_record_dose).
class DoseEvent < ApplicationRecord
  belongs_to :prescription
  belongs_to :family
  belongs_to :reminder, optional: true
  belongs_to :user, optional: true

  enum :status, { taken: 0, skipped: 1 }
  enum :source, { web: 0, telegram: 1, api: 2 }

  validates :recorded_at, presence: true

  before_validation :set_recorded_at
  # The dose of the plan may change later; this one was taken as it was then.
  before_validation(on: :create) { self.granules ||= prescription&.granules_per_dose }

  scope :for_family, ->(family) { where(family: family) }
  scope :recent, -> { order(recorded_at: :desc) }

  private

  def set_recorded_at
    self.recorded_at ||= Time.current
  end
end
