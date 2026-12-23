require "test_helper"

class PrescriptionsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
  end

  test "create deducts from inventory" do
    remedy = remedies(:belladonna)
    original = remedy.remaining_granules

    post prescriptions_url, params: {
      prescription: {
        remedy_id: remedy.id,
        granules_per_dose: 3,
        doses_per_day: 3,
        days: 3,
        reminders_enabled: false
      }
    }

    assert_response :redirect
    remedy.reload
    assert_equal original - 27, remedy.remaining_granules
  end

  test "create fails with insufficient stock" do
    remedy = remedies(:nux_vomica)  # only 12 remaining

    post prescriptions_url, params: {
      prescription: {
        remedy_id: remedy.id,
        granules_per_dose: 5,
        doses_per_day: 3,
        days: 3,
        reminders_enabled: false
      }
    }

    assert_response :unprocessable_entity
    remedy.reload
    assert_equal 12, remedy.remaining_granules  # unchanged
  end

  test "edit renders form" do
    rx = prescriptions(:active_belladonna)
    get edit_prescription_url(rx)
    assert_response :success
  end

  test "the form proposes one reminder time per daily dose, or the course's own times" do
    get new_prescription_url
    assert_equal %w[08:00 14:00 20:00], proposed_times

    rx = prescriptions(:active_belladonna)
    rx.update!(doses_per_day: 2)
    get edit_prescription_url(rx)
    assert_equal %w[08:00 20:00], proposed_times

    rx.update!(reminder_times: %w[07:15])
    get edit_prescription_url(rx)
    assert_equal %w[07:15], proposed_times
  end

  test "a form sent with an empty plan comes back with its errors" do
    post prescriptions_url, params: {
      prescription: { remedy_id: remedies(:belladonna).id, granules_per_dose: "", doses_per_day: "", days: "", reminders_enabled: false }
    }
    assert_response :unprocessable_entity
  end

  test "empty and repeated reminder times schedule nothing extra" do
    travel_to Time.zone.local(2026, 12, 22, 7)
    post prescriptions_url, params: {
      prescription: { remedy_id: remedies(:belladonna).id, granules_per_dose: 1, doses_per_day: 2, days: 2,
                      reminders_enabled: true, reminder_times: [ "20:00", "", "08:00", "20:00" ] }
    }

    rx = Prescription.order(:id).last
    assert_equal %w[08:00 20:00], rx.reminder_times
    assert_equal 4, rx.reminders.count
  end

  test "form and course page warn when the reminders reach nobody" do
    rx = prescriptions(:active_belladonna) # created by marco, who has no channel
    rx.update!(reminders_enabled: true, reminder_times: %w[08:00])

    [ new_prescription_url, edit_prescription_url(rx), prescription_url(rx) ].each do |page|
      get page
      assert_select "[data-reminder-warning]", { count: 1 }, page
      assert_select "[data-reminder-warning] a[href='#{settings_path}']"
    end

    sign_in users(:sofia) # linked, but the reminders of this course go to marco
    get new_prescription_url
    assert_select "[data-reminder-warning]", count: 0
    get prescription_url(rx)
    assert_select "[data-reminder-warning]", text: /marco@test\.com/

    rx.update_columns(user_id: nil)
    get prescription_url(rx)
    assert_select "[data-reminder-warning]", text: /deleted their account/

    rx.update_columns(user_id: users(:sofia).id)
    get prescription_url(rx)
    assert_select "[data-reminder-warning]", count: 0
  end

  test "the course page lists the recorded doses and offers to correct them" do
    rx = prescriptions(:active_belladonna)
    reminder = rx.reminders.create!(scheduled_at: 1.hour.ago)
    answered = reminder.record_outcome!(status: :taken, user: users(:marco), source: :web)
    loose = rx.dose_events.create!(family: rx.family, status: :skipped, source: :web)

    get prescription_url(rx)
    assert_select "#dose_event_#{answered.id}" do
      assert_select "input[name=reminder_id][value='#{reminder.id}']"
      assert_select "input[name=status][value=skipped]"
    end
    assert_select "#dose_event_#{loose.id}" do
      assert_select "input[name=dose_event_id][value='#{loose.id}']"
      assert_select "input[name=status][value=taken]"
    end

    rx.cancelled!
    get prescription_url(rx)
    assert_select "li[id^=dose_event_]", count: 2
    assert_select "li[id^=dose_event_] form", count: 0
  end

  test "edit is blocked on a non-active prescription" do
    rx = prescriptions(:completed_nux)
    get edit_prescription_url(rx)
    assert_redirected_to prescription_url(rx)
  end

  test "update is blocked on a non-active prescription and changes no inventory" do
    rx = prescriptions(:completed_nux)
    remedy = rx.remedy
    original = remedy.remaining_granules

    patch prescription_url(rx), params: {
      prescription: { granules_per_dose: 9, doses_per_day: 3, days: 3, remedy_id: remedy.id, reminders_enabled: false }
    }

    assert_redirected_to prescription_url(rx)
    assert_equal original, remedy.reload.remaining_granules
    assert rx.reload.completed?
  end

  test "update with same remedy applies inventory delta" do
    rx = prescriptions(:active_belladonna)
    remedy = rx.remedy
    original = remedy.remaining_granules # 65

    # Change from 3x3x3=27 to 3x3x5=45 (delta +18)
    patch prescription_url(rx), params: {
      prescription: { granules_per_dose: 3, doses_per_day: 3, days: 5, remedy_id: remedy.id, reminders_enabled: false }
    }

    assert_response :redirect
    remedy.reload
    assert_equal original - (45 - 27), remedy.remaining_granules
  end

  test "update with decreased doses returns granules" do
    rx = prescriptions(:active_belladonna)
    rx.update_columns(started_at: Time.current)
    remedy = rx.remedy
    original = remedy.remaining_granules # 65

    # Change from 3x3x3=27 to 3x1x3=9 (delta -18, returns 18).
    # 65 + 18 = 83 would exceed the 80-granule tube capacity, so it caps at 80.
    patch prescription_url(rx), params: {
      prescription: { granules_per_dose: 3, doses_per_day: 1, days: 3, remedy_id: remedy.id, reminders_enabled: false }
    }

    assert_response :redirect
    remedy.reload
    assert_equal [ original + (27 - 9), remedy.total_granules ].min, remedy.remaining_granules
    assert_operator remedy.remaining_granules, :<=, remedy.total_granules
  end

  test "update with different remedy swaps inventory" do
    rx = prescriptions(:active_belladonna)
    rx.update_columns(started_at: Time.current)
    old_remedy = rx.remedy # belladonna, 65 remaining
    new_remedy = remedies(:nux_vomica) # 12 remaining

    # Change remedy, new prescription: 1x1x1=1 (small enough for nux_vomica stock)
    patch prescription_url(rx), params: {
      prescription: { remedy_id: new_remedy.id, granules_per_dose: 1, doses_per_day: 1, days: 1, reminders_enabled: false }
    }

    assert_response :redirect
    old_remedy.reload
    new_remedy.reload
    # Old remedy gets 27 back (original total_deducted), capped at its 80-granule capacity.
    assert_equal [ 65 + 27, old_remedy.total_granules ].min, old_remedy.remaining_granules
    assert_operator old_remedy.remaining_granules, :<=, old_remedy.total_granules
    # New remedy loses 1
    assert_equal 12 - 1, new_remedy.remaining_granules
  end

  test "update refuses fewer days than have gone by, in the user's language" do
    users(:marco).update!(locale: "it")
    rx = prescriptions(:active_belladonna) # all 3 days gone by

    patch prescription_url(rx), params: {
      prescription: { remedy_id: rx.remedy_id, granules_per_dose: 3, doses_per_day: 3, days: 2, reminders_enabled: false }
    }

    assert_response :unprocessable_entity
    assert_select "li", text: "Giorni devono essere almeno 3: 27 granuli di questa cura sono già stati usati"
    assert_equal 65, rx.remedy.reload.remaining_granules
  end

  test "create rejects cross-family remedy_id and does not deduct" do
    foreign = remedies(:bianchi_arnica)
    original = foreign.remaining_granules

    post prescriptions_url, params: {
      prescription: {
        remedy_id: foreign.id,
        granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: false
      }
    }

    assert_response :not_found
    assert_equal original, foreign.reload.remaining_granules
    assert_equal 0, foreign.prescriptions.count
  end

  test "create rejects cross-family family_member_id" do
    remedy = remedies(:belladonna)
    original = remedy.remaining_granules

    post prescriptions_url, params: {
      prescription: {
        remedy_id: remedy.id,
        family_member_ids: [ family_members(:luigi_member).id ],
        granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: false
      }
    }

    assert_response :not_found
    assert_equal original, remedy.reload.remaining_granules
  end

  test "create rejects a cross-family id mixed into multiple members and creates nothing" do
    remedy = remedies(:belladonna)
    original = remedy.remaining_granules
    marco = family_members(:marco_member)
    foreign = family_members(:luigi_member)

    assert_no_difference -> { Prescription.count } do
      post prescriptions_url, params: {
        prescription: {
          remedy_id: remedy.id,
          family_member_ids: [ marco.id, foreign.id ],
          granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: false
        }
      }
    end

    assert_response :not_found
    assert_equal original, remedy.reload.remaining_granules
  end

  test "create with multiple members creates one prescription per member and deducts the total" do
    remedy = remedies(:belladonna) # 65/80 remaining
    marco = family_members(:marco_member)
    sofia = family_members(:sofia_member)
    existing_ids = Prescription.ids

    assert_difference -> { Prescription.count }, 2 do
      post prescriptions_url, params: {
        prescription: {
          remedy_id: remedy.id,
          family_member_ids: [ marco.id, sofia.id ],
          granules_per_dose: 3, doses_per_day: 3, days: 3, reminders_enabled: false
        }
      }
    end

    assert_response :redirect
    remedy.reload
    assert_equal 65 - (27 * 2), remedy.remaining_granules

    created = Prescription.where.not(id: existing_ids)
    assert_equal 2, created.count
    assert_equal [ 27, 27 ], created.pluck(:total_deducted)
    assert_equal [ marco.id, sofia.id ].sort, created.pluck(:family_member_id).sort
  end

  test "create with multiple members rolls back entirely when the total exceeds stock" do
    remedy = remedies(:nux_vomica) # only 12 remaining
    marco = family_members(:marco_member)
    sofia = family_members(:sofia_member)
    original = remedy.remaining_granules

    # 7 granules/person x 2 people = 14, more than the 12 available -- the
    # upfront total pre-check must reject this before creating either record.
    assert_no_difference -> { Prescription.count } do
      post prescriptions_url, params: {
        prescription: {
          remedy_id: remedy.id,
          family_member_ids: [ marco.id, sofia.id ],
          granules_per_dose: 7, doses_per_day: 1, days: 1, reminders_enabled: false
        }
      }
    end

    assert_response :unprocessable_entity
    assert_equal original, remedy.reload.remaining_granules
    assert_equal 0, remedy.prescriptions.where(family_member_id: [ marco.id, sofia.id ]).count
  end

  test "update rejects swapping to a cross-family remedy" do
    rx = prescriptions(:active_belladonna)
    foreign = remedies(:bianchi_arnica)
    original = foreign.remaining_granules

    patch prescription_url(rx), params: {
      prescription: { remedy_id: foreign.id, granules_per_dose: 1, doses_per_day: 1, days: 1, reminders_enabled: false }
    }

    assert_response :not_found
    assert_equal original, foreign.reload.remaining_granules
  end

  test "duplicate renders new form with pre-filled values" do
    rx = prescriptions(:active_belladonna)
    get duplicate_prescription_url(rx)
    assert_response :success
  end

  test "cancel transitions prescription to cancelled" do
    rx = prescriptions(:active_belladonna)
    patch cancel_prescription_url(rx)
    assert_response :redirect
    rx.reload
    assert_equal "cancelled", rx.status
  end

  test "index paginates results and page 2 shows the remainder" do
    remedy = remedies(:belladonna)
    family = families(:rossi)
    user = users(:marco)
    25.times do
      Prescription.create!(family: family, remedy: remedy, user: user,
                            granules_per_dose: 1, doses_per_day: 1, days: 1, status: :completed)
    end
    # 2 fixtures (rossi) + 25 new = 27 total for this family.

    get prescriptions_url
    assert_response :success
    assert_equal 24, response.body.scan('class="block p-4"').size

    get prescriptions_url(page: 2)
    assert_response :success
    assert_equal 3, response.body.scan('class="block p-4"').size
  end

  test "pagination does not leak other families' prescriptions" do
    remedy = remedies(:belladonna)
    family = families(:rossi)
    user = users(:marco)
    25.times do
      Prescription.create!(family: family, remedy: remedy, user: user,
                            granules_per_dose: 1, doses_per_day: 1, days: 1, status: :completed)
    end
    # A prescription belonging to a different family should never leak onto
    # marco's (rossi) paginated pages, no matter how many rossi records exist.
    Prescription.create!(family: families(:bianchi), remedy: remedies(:bianchi_arnica), user: users(:luigi),
                          granules_per_dose: 1, doses_per_day: 1, days: 1, status: :completed)

    get prescriptions_url
    assert_response :success
    assert_no_match "Arnica Montana", response.body

    get prescriptions_url(page: 2)
    assert_response :success
    assert_no_match "Arnica Montana", response.body
  end

  test "index.csv exports family prescription history as CSV, excluding other families" do
    Prescription.create!(family: families(:bianchi), remedy: remedies(:bianchi_arnica), user: users(:luigi),
                          granules_per_dose: 1, doses_per_day: 1, days: 1, status: :completed)

    get prescriptions_url(format: :csv)

    assert_response :success
    assert_equal "text/csv", response.media_type
    assert_match "Belladonna 30CH", response.body
    assert_no_match "Arnica Montana", response.body
  end

  test "index.csv header row uses the export column labels" do
    get prescriptions_url(format: :csv)

    header = response.body.lines.first
    assert_match "Remedy", header
    assert_match "Protocol", header
    assert_match "Total Deducted", header
    assert_match "Created By", header
  end

  test "index.csv includes a data row with the expected columns for a known prescription" do
    rx = prescriptions(:active_belladonna)
    get prescriptions_url(format: :csv)

    row = response.body.lines.find { |line| line.include?("Marco") }
    assert row, "expected a CSV row for the active_belladonna prescription (member Marco)"
    assert_includes row, rx.remedy.display_name
    assert_includes row, rx.protocol_summary
    assert_includes row, rx.total_deducted.to_s
    assert_includes row, "Active"
    assert_includes row, rx.user.email
  end

  test "index.csv sets an attachment filename with today's date" do
    get prescriptions_url(format: :csv)

    assert_match(/attachment/, response.headers["Content-Disposition"])
    assert_match(/remedium-prescriptions-\d{4}-\d{2}-\d{2}\.csv/, response.headers["Content-Disposition"])
  end

  test "index.csv is not limited by the html per-page pagination" do
    remedy = remedies(:belladonna)
    family = families(:rossi)
    user = users(:marco)
    25.times do
      Prescription.create!(family: family, remedy: remedy, user: user,
                            granules_per_dose: 1, doses_per_day: 1, days: 1, status: :completed)
    end
    # 2 fixtures (rossi) + 25 new = 27 total for this family -- more than the
    # 24-per-page html limit, and the CSV must still include all of them.

    get prescriptions_url(format: :csv)
    assert_response :success

    data_rows = response.body.lines.drop(1)
    assert_equal 27, data_rows.size
  end

  test "show renders a Print and Export CSV affordance" do
    rx = prescriptions(:active_belladonna)
    get prescription_url(rx)

    assert_response :success
    assert_match(/prescriptions\.csv/, response.body)
    assert_match(/print=1/, response.body)
  end

  test "show with print=1 renders the print-friendly hint" do
    rx = prescriptions(:active_belladonna)
    get prescription_url(rx, print: 1)

    assert_response :success
    assert_match "Ready to print", response.body
  end

  test "show without print param does not render the print-friendly hint" do
    rx = prescriptions(:active_belladonna)
    get prescription_url(rx)

    assert_response :success
    assert_no_match "Ready to print", response.body
  end

  private

  def proposed_times
    css_select("[data-reminder-times-target=list] input").map { |input| input["value"] }
  end
end
