require "test_helper"

class FamilyMembersControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup { sign_in users(:marco) }

  test "create adds a member to the current family" do
    assert_difference -> { families(:rossi).family_members.count }, 1 do
      post family_members_url, params: { family_member: { name: "Giulia" } }
    end
    assert_redirected_to settings_path
  end

  test "destroy removes a own-family member" do
    member = family_members(:sofia_member)
    assert_difference -> { families(:rossi).family_members.count }, -1 do
      delete family_member_url(member)
    end
    assert_redirected_to settings_path
  end

  test "show 404s on another family's member" do
    get family_member_url(family_members(:luigi_member))
    assert_response :not_found
  end

  test "show requires sign in" do
    sign_out users(:marco)
    get family_member_url(family_members(:marco_member))
    assert_redirected_to new_user_session_url
  end

  test "show reports progress and adherence of an active course" do
    course = prescriptions(:active_belladonna) # 3 doses/day x 3 days = 9 doses
    3.times { log_dose(course, :taken) }
    log_dose(course, :skipped)

    get family_member_url(family_members(:marco_member))

    assert_response :success
    assert_select "h1", text: "Marco"
    assert_select "#course_prescription_#{course.id}" do
      assert_select "progress[value='44'][max='100']" # 4 of 9 recorded
      assert_select "span", text: "Adherence 33%"     # 3 of 9 taken
      assert_select "span", text: "3 of 9 doses taken, 1 skipped"
    end
  end

  test "show separates past courses and leaves out other members' ones" do
    member = family_members(:marco_member)
    completed = create_course(member, remedies(:nux_vomica), status: :completed)
    cancelled = create_course(member, remedies(:belladonna), status: :cancelled)
    sofias = create_course(family_members(:sofia_member), remedies(:nux_vomica), status: :completed)
    2.times { log_dose(completed, :taken) }

    get family_member_url(member)

    assert_select "progress", count: 1 # only the active fixture course
    assert_select "#course_prescription_#{completed.id}" do
      assert_select "span", text: "Completed"
      assert_select "span", text: "Adherence 50%"
    end
    assert_select "#course_prescription_#{cancelled.id} span", text: "Cancelled"
    assert_select "#course_prescription_#{sofias.id}", count: 0
  end

  test "show keeps only the latest 20 past courses" do
    member = family_members(:sofia_member)
    courses = Array.new(21) do |i|
      create_course(member, remedies(:belladonna), status: :completed, started_at: (i + 1).days.ago)
    end

    get family_member_url(member)

    assert_select "li[id^=course_prescription_]", count: 20
    assert_select "#course_prescription_#{courses.first.id}"
    assert_select "#course_prescription_#{courses.last.id}", count: 0
  end

  test "show ranks the five most prescribed remedies" do
    member = family_members(:sofia_member)
    remedies = Array.new(6) do |i|
      families(:rossi).remedies.create!(name: "Ranked #{i}", potency: "30", scale: "CH", total_granules: 80, remaining_granules: 80)
    end
    remedies.each_with_index { |remedy, i| (i + 1).times { create_course(member, remedy, status: :completed) } }

    get family_member_url(member)

    assert_equal remedies.reverse.first(5).map { |remedy| "top_remedy_#{remedy.id}" }, css_select("ol li").map { |li| li["id"] }
    assert_select "#top_remedy_#{remedies.last.id} span", text: "6 prescriptions"
  end

  test "show renders empty states for a member without courses, in Italian" do
    users(:marco).update!(locale: "it")
    get family_member_url(family_members(:sofia_member))
    assert_response :success
    assert_select "h2", text: "Cure in corso"
    assert_select "p", text: "Nessuna cura in corso."
    assert_select "p", text: "Nessun rimedio prescritto finora."
  end

  test "show renders courses in Italian" do
    users(:marco).update!(locale: "it")
    course = prescriptions(:active_belladonna)
    log_dose(course, :taken)

    get family_member_url(family_members(:marco_member))

    assert_response :success
    assert_select "#course_prescription_#{course.id} span", text: "Dosi prese: 1 su 9, saltate: 0"
    assert_select "ol span", text: "1 prescrizione"
  end

  test "settings links each member to their page" do
    get settings_url
    member = family_members(:sofia_member)
    assert_select "a[href='#{family_member_path(member)}']", text: "Sofia"
  end

  test "tenant isolation: cannot destroy another family's member" do
    foreign = family_members(:luigi_member)
    assert_no_difference -> { FamilyMember.count } do
      delete family_member_url(foreign)
    end
    assert_response :not_found
  end

  private

  def create_course(member, remedy, status:, started_at: 5.days.ago)
    families(:rossi).prescriptions.create!(
      remedy: remedy, family_member: member, user: users(:marco), status: status, started_at: started_at,
      granules_per_dose: 1, doses_per_day: 2, days: 2
    )
  end

  def log_dose(prescription, status)
    prescription.dose_events.create!(family: prescription.family, user: users(:marco), status: status, source: :web)
  end
end
