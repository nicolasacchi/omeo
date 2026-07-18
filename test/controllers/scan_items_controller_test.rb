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

  test "destroy removes an own-family scan item (per-row skip)" do
    item = scan_items(:item_low_conf)

    delete scan_item_url(item)
    assert_response :redirect

    assert_not ScanItem.exists?(item.id)
  end

  test "tenant isolation: cannot destroy another family's scan item" do
    foreign = scan_items(:bianchi_item)

    delete scan_item_url(foreign)
    assert_response :not_found
    assert ScanItem.exists?(foreign.id), "foreign scan item must survive the attempted delete"
  end

  test "confirm after skipping an item merges only the remaining items" do
    session = scan_sessions(:pending_scan)
    skipped = scan_items(:item_low_conf)

    delete scan_item_url(skipped)
    assert_response :redirect

    patch confirm_scan_session_url(session)
    assert_response :redirect
    assert_equal "confirmed", session.reload.status

    pulsatilla = families(:rossi).remedies.find_by("name LIKE ?", "%Pulsatilla%")
    assert pulsatilla, "the remaining item should have been merged into inventory"
    assert_equal 80, pulsatilla.remaining_granules

    assert_nil families(:rossi).remedies.find_by(name: "Unknown"), "the skipped item must not be merged"
  end

  test "skipping every row still leaves a working Cancel control on the review page" do
    session = scan_sessions(:pending_scan)

    delete scan_item_url(scan_items(:item_one))
    assert_response :redirect
    delete scan_item_url(scan_items(:item_low_conf))
    assert_response :redirect

    get scan_session_url(session)
    assert_response :success
    assert_select "form[action=?] input[name=?][value=patch]", cancel_scan_session_path(session), "_method"
  end
end
