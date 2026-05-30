require "test_helper"

class ScanItemsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
  end

  test "update edits a own-family scan item and marks it corrected" do
    item = scan_items(:item_one)

    patch scan_item_url(item), params: {
      scan_item: { remedy_name: "Pulsatilla Nigricans", potency: "200", scale: "K", tube_type: "globuli" }
    }
    assert_response :success

    item.reload
    assert_equal "Pulsatilla Nigricans", item.remedy_name
    assert_equal "globuli", item.tube_type
    assert item.corrected?
  end

  test "tenant isolation: cannot update another family's scan item" do
    foreign = scan_items(:bianchi_item)

    patch scan_item_url(foreign), params: { scan_item: { remedy_name: "Hacked" } }
    assert_response :not_found
    assert_equal "Arnica Montana", foreign.reload.remedy_name
  end
end
