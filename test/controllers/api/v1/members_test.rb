require "test_helper"
require "api_test_helper"

class Api::V1::MembersTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  test "lists the family's members with their active prescriptions" do
    api(:get, "/members")
    assert_response :success
    assert_equal [ [ "Marco", 1 ], [ "Sofia", 0 ] ], data.map { |member| member.values_at("name", "active_prescriptions") }
  end

  test "shows a member" do
    member = family_members(:marco_member)
    api(:get, "/members/#{member.id}")
    assert_response :success
    assert_equal({ "id" => member.id, "name" => "Marco", "active_prescriptions" => 1, "created_at" => member.created_at.iso8601 }, data)
  end

  test "adds a member to the token's family" do
    api(:post, "/members", params: { name: "Giulia", family_id: families(:bianchi).id })
    assert_response :created
    assert_equal "Giulia", families(:rossi).family_members.find(data["id"]).name
  end

  test "refuses a member without a name" do
    assert_no_difference -> { FamilyMember.count } do
      api(:post, "/members", params: {})
    end
    assert_response :unprocessable_entity
    assert_equal [ "name" ], error["details"].keys
  end

  test "renames a member" do
    member = family_members(:sofia_member)
    api(:patch, "/members/#{member.id}", params: { name: "Sofia R." })
    assert_response :success
    assert_equal "Sofia R.", data["name"]
    assert_equal "Sofia R.", member.reload.name
  end

  test "removes a member but keeps their prescriptions" do
    api(:delete, "/members/#{family_members(:marco_member).id}")
    assert_response :success
    assert_equal({ "deleted" => true }, data)
    assert_not FamilyMember.exists?(family_members(:marco_member).id)
    assert_nil prescriptions(:active_belladonna).reload.family_member_id
  end

  test "another family's member is not found" do
    foreign = family_members(:luigi_member)
    [ [ :get, nil ], [ :patch, { name: "Stolen" } ], [ :delete, nil ] ].each do |method, params|
      api(method, "/members/#{foreign.id}", params: params)
      assert_response :not_found
      assert_equal "not_found", error["code"]
    end
    assert_equal "Luigi", foreign.reload.name
  end
end
