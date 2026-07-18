require "test_helper"

class UserTest < ActiveSupport::TestCase
  # C1: a self-delete must never cascade into OTHER family members' data.
  # marco is the *creator* (user_id) of a prescription made *for* sofia
  # (family_member) -- that's the scenario the old dependent: :destroy wiped out.
  test "destroying a user nullifies (not destroys) prescriptions they created, and their reminders survive" do
    marco = users(:marco)
    prescription = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: marco,
      family_member: family_members(:sofia_member),
      granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: true
    )
    reminder = prescription.reminders.create!(scheduled_at: 1.hour.from_now, channel: :telegram)

    assert_no_difference -> { Prescription.count } do
      marco.destroy
    end

    assert Prescription.exists?(prescription.id)
    assert_nil prescription.reload.user_id
    assert Reminder.exists?(reminder.id), "the prescription's reminders must survive too"
  end

  test "destroying a user nullifies (not destroys) inventory adjustments they recorded" do
    marco = users(:marco)
    adjustment = InventoryAdjustment.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: marco,
      adjustment_type: :recount, previous_granules: 65, new_granules: 60
    )

    marco.destroy

    assert InventoryAdjustment.exists?(adjustment.id), "adjustment audit trail must survive the user's account deletion"
    assert_nil adjustment.reload.user_id
  end

  test "destroying a user does not touch prescriptions created by other family members" do
    sofia = users(:sofia)
    prescription = Prescription.create!(
      family: families(:rossi), remedy: remedies(:belladonna), user: sofia,
      granules_per_dose: 3, doses_per_day: 3, days: 3
    )

    users(:marco).destroy

    assert_equal sofia.id, prescription.reload.user_id
  end

  test "destroying a user destroys family invites they sent" do
    marco = users(:marco)
    invite = FamilyInvite.create!(family: families(:rossi), invited_by: marco, email: "new-member@test.com")

    marco.destroy

    assert_not FamilyInvite.exists?(invite.id)
  end

  test "is configured with the lockable devise module" do
    assert_includes User.devise_modules, :lockable
  end

  test "lock_access! marks the account as locked, unlock_access! reverses it" do
    marco = users(:marco)
    refute marco.access_locked?

    marco.lock_access!
    assert marco.reload.access_locked?

    marco.unlock_access!
    refute marco.reload.access_locked?
  end

  test "valid_for_authentication? locks the account after the maximum failed attempts" do
    marco = users(:marco)

    (Devise.maximum_attempts - 1).times { marco.valid_for_authentication? { false } }
    refute marco.reload.access_locked?, "must not lock before the maximum is reached"

    marco.valid_for_authentication? { false }
    assert marco.reload.access_locked?, "must lock once the maximum is reached"
  end
end
