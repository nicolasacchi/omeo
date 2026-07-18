require "test_helper"

class FamilyTest < ActiveSupport::TestCase
  # C6: Remedy has_many :prescriptions/:inventory_adjustments, dependent:
  # :restrict_with_error, so Family must destroy prescriptions + inventory
  # adjustments before it destroys remedies (see the association order and
  # comment in app/models/family.rb) -- otherwise the restrict blocks each
  # Remedy#destroy and family.destroy raises trying to delete the still-
  # referenced family row.
  test "destroying a populated family (remedies, prescriptions, inventory adjustments) succeeds cleanly" do
    family = Family.create!(name: "Test Family", low_stock_threshold_percent: 20)
    user = User.create!(email: "owner@test.com", password: "password123", family: family)
    member = family.family_members.create!(name: "Kid")
    remedy = family.remedies.create!(
      name: "Arnica Montana", potency: "30", scale: "CH",
      total_granules: 80, remaining_granules: 80
    )
    prescription = Prescription.create!(
      family: family, remedy: remedy, user: user, family_member: member,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )
    adjustment = InventoryAdjustment.create!(
      family: family, remedy: remedy, user: user,
      adjustment_type: :recount, previous_granules: 80, new_granules: 70
    )

    assert_difference -> { Family.count }, -1 do
      assert family.destroy, family.errors.full_messages.join(", ")
    end

    assert_not Remedy.exists?(remedy.id)
    assert_not Prescription.exists?(prescription.id)
    assert_not InventoryAdjustment.exists?(adjustment.id)
    assert_not User.exists?(user.id)
  end

  test "low_stock_threshold_percent must be between 1 and 100" do
    family = families(:rossi)

    family.low_stock_threshold_percent = 0
    assert_not family.valid?

    family.low_stock_threshold_percent = 101
    assert_not family.valid?

    family.low_stock_threshold_percent = 50
    assert family.valid?
  end
end
