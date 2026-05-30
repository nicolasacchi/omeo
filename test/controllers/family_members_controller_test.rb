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

  test "tenant isolation: cannot destroy another family's member" do
    foreign = family_members(:luigi_member)
    assert_no_difference -> { FamilyMember.count } do
      delete family_member_url(foreign)
    end
    assert_response :not_found
  end
end
