class FamilyMember < ApplicationRecord
  belongs_to :family
  has_many :prescriptions, dependent: :nullify

  validates :name, presence: true

  scope :for_family, ->(family) { where(family: family) }
end
