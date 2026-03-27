class Family < ApplicationRecord
  has_many :users, dependent: :destroy
  has_many :family_members, dependent: :destroy
  has_many :remedies, dependent: :destroy
  has_many :scan_sessions, dependent: :destroy
  has_many :prescriptions, dependent: :destroy
  has_many :inventory_adjustments, dependent: :destroy
  has_many :family_invites, dependent: :destroy

  validates :name, presence: true
  validates :low_stock_threshold_percent, numericality: { in: 1..100 }
end
