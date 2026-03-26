class Prescription < ApplicationRecord
  belongs_to :family
  belongs_to :remedy
  belongs_to :family_member, optional: true
  belongs_to :user

  has_many :reminders, dependent: :destroy

  enum :status, { active: 0, completed: 1, cancelled: 2 }

  validates :granules_per_dose, numericality: { greater_than: 0 }
  validates :doses_per_day, numericality: { greater_than: 0 }
  validates :days, numericality: { greater_than: 0 }

  before_create :calculate_total_deducted
  before_create :set_started_at

  scope :for_family, ->(family) { where(family: family) }

  def calculate_total_deducted
    self.total_deducted = granules_per_dose * doses_per_day * days
  end

  def sufficient_stock?
    calculate_total_deducted
    remedy.remaining_granules >= total_deducted
  end

  def deduct_from_inventory!
    remedy.with_lock do
      remedy.update!(remaining_granules: remedy.remaining_granules - total_deducted)
    end
  end

  def schedule_reminders!
    return unless reminders_enabled? && reminder_times.present?

    start = started_at || Time.current
    days.times do |day_offset|
      reminder_times.each do |time_str|
        hour, minute = time_str.split(":").map(&:to_i)
        scheduled = (start + day_offset.days).change(hour: hour, min: minute)
        reminders.create!(scheduled_at: scheduled, channel: :telegram) if scheduled > Time.current
      end
    end
  end

  def recalculate_and_reconcile_inventory!(old_remedy, old_total)
    self.total_deducted = granules_per_dose * doses_per_day * days
    save!

    if remedy_id == old_remedy.id
      delta = total_deducted - old_total
      remedy.with_lock do
        remedy.update!(remaining_granules: remedy.remaining_granules - delta)
      end
    else
      old_remedy.with_lock do
        old_remedy.update!(remaining_granules: old_remedy.remaining_granules + old_total)
      end
      remedy.with_lock do
        remedy.update!(remaining_granules: remedy.remaining_granules - total_deducted)
      end
    end
  end

  def protocol_summary
    "#{granules_per_dose}g x #{doses_per_day}/day x #{days}d = #{total_deducted}g"
  end

  private

  def set_started_at
    self.started_at ||= Time.current
  end
end
