class Family < ApplicationRecord
  has_many :users, dependent: :destroy
  has_many :family_members, dependent: :destroy
  # Order matters here: Remedy has_many :prescriptions/:inventory_adjustments,
  # dependent: :restrict_with_error, so those two associations MUST be
  # destroyed before :remedies runs its own dependent: :destroy callback --
  # before_destroy callbacks fire in declaration order. Declaring :remedies
  # first would leave remedies with prescriptions/adjustments still attached,
  # restrict_with_error would block their destroy, and family.destroy would
  # raise a foreign-key error when it then tried to delete the family row.
  has_many :prescriptions, dependent: :destroy
  has_many :dose_events, dependent: :destroy
  has_many :inventory_adjustments, dependent: :destroy
  has_many :remedies, dependent: :destroy
  has_many :scan_sessions, dependent: :destroy
  has_many :family_invites, dependent: :destroy

  validates :name, presence: true
  validates :low_stock_threshold_percent, numericality: { in: 1..100 }
end
