require "test_helper"
require "api_test_helper"

# What an agent does through the API is told apart from what people do, on the
# web pages of the same records too.
class Api::V1::ViaTest < ActionDispatch::IntegrationTest
  include ApiTestHelper
  include Devise::Test::IntegrationHelpers

  NAME = "<b>Muse</b>"

  setup do
    @remedy = remedies(:belladonna)
    @token = ApiToken.issue!(user: users(:marco), name: NAME, access: :write).plaintext
  end

  test "the pages name the token as text" do
    api :post, "/remedies/#{@remedy.id}/adjustments", params: { type: "recount", new_granules: 60 }, token: @token
    api :post, "/prescriptions", params: { remedy_id: @remedy.id, granules_per_dose: 1, doses_per_day: 1, days: 1 }, token: @token
    course = Prescription.find(data.sole["id"])
    api :post, "/prescriptions/#{course.id}/doses", params: { status: "taken" }, token: @token
    dose_id = data["dose"]["id"]

    sign_in users(:marco)
    { remedy_path(@remedy) => "span", prescription_path(course) => "dd", activity_path => "p" }.each do |path, element|
      get path
      assert_response :success
      assert_select element, text: /via <b>Muse<\/b>/
      assert_select "b", text: "Muse", count: 0
    end
    get prescription_path(course)
    assert_select "#dose_event_#{dose_id} span", text: /via <b>Muse<\/b>/
  end

  test "what a person does on the web names no token" do
    sign_in users(:marco)
    post remedy_adjustments_path(@remedy), params: { inventory_adjustment: { new_granules: 60, adjustment_type: "recount" } }
    post dose_events_path, params: { prescription_id: prescriptions(:active_belladonna).id, status: "taken" }

    assert_equal [ "recount", nil ], @remedy.inventory_adjustments.order(:id).last.values_at(:adjustment_type, :via)
    assert_nil DoseEvent.sole.via
    get remedy_path(@remedy)
    assert_select "main span", text: /\Avia /, count: 0
  end
end
