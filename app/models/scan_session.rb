class ScanSession < ApplicationRecord
  belongs_to :family
  belongs_to :user
  has_many :scan_items, dependent: :destroy
  has_one_attached :image

  enum :source, { web: 0, telegram: 1 }
  enum :status, { processing: 0, pending_review: 1, confirmed: 2, cancelled: 3 }

  scope :for_family, ->(family) { where(family: family) }
end
