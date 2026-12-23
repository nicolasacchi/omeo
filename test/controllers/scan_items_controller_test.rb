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

  test "filling in potency and scale one after the other makes an unclear tube clear" do
    item = unclear_item

    save_row(item, potency: "30")
    assert_response :ok
    assert item.reload.unclear?

    save_row(item, scale: "CH")
    assert_response :reset_content
    assert_not item.reload.unclear?
    assert_equal %w[30 CH], [ item.potency, item.scale ]
  end

  test "emptying the potency makes a clear tube unclear" do
    item = scan_items(:item_one)

    save_row(item, potency: "")
    assert_response :reset_content
    assert item.reload.unclear?
  end

  test "an unusable potency is refused and the tube stays unclear" do
    item = unclear_item

    save_row(item, potency: "abc", scale: "CH")
    assert_response :unprocessable_entity
    assert item.reload.unclear?
    assert_nil item.potency.presence
  end

  test "a doubtful but complete tube can be accepted as it is" do
    item = unclear_item(potency: "30", scale: "CH")

    patch scan_item_url(item), params: { scan_item: { unclear: false } }, as: :json
    assert_response :reset_content
    assert_not item.reload.unclear?
  end

  test "correcting a doubtful name makes the tube clear, editing its brand does not" do
    item = unclear_item(remedy_name: "Vomica", potency: "30", scale: "CH")

    save_row(item, brand: "Cemon")
    assert_response :ok
    assert item.reload.unclear?

    save_row(item, remedy_name: "Nux Vomica")
    assert_response :reset_content
    assert_equal [ "Nux Vomica", false ], [ item.reload.remedy_name, item.unclear ]
  end

  test "a page left open cannot change a tube after the scan was confirmed" do
    item = unclear_item
    item.scan_session.confirm_and_merge!

    save_row(item, potency: "30", scale: "CH")
    assert_response :conflict
    assert item.reload.unclear?, "a tube completed here would never reach the inventory"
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

  private

  def unclear_item(**attributes)
    scan_sessions(:pending_scan).scan_items.create!({ remedy_name: "Sulphur", brand: "Boiron", unclear: true }.merge(attributes))
  end

  # Like the inline editor, which always sends every field of the row as text.
  def save_row(item, **edits)
    row = %w[remedy_name potency scale tube_type brand estimated_granules].index_with { |field| item[field].to_s }
    patch scan_item_url(item), params: { scan_item: row.merge(edits.stringify_keys) }, as: :json
  end
end
