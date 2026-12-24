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

  test "an edit that changes what a confirm does to the stock reloads the page, others don't" do
    item = scan_sessions(:pending_scan).scan_items.create!(
      remedy_name: "Belladonna", potency: "30", scale: "CH", tube_type: "granules", estimated_granules: 80
    )

    save_row(item, estimated_granules: 40)
    assert_response :reset_content
    save_row(item.reload, brand: "Boiron")
    assert_response :ok
    save_row(item.reload, potency: "200")
    assert_response :reset_content
    save_row(item.reload, estimated_granules: 60)
    assert_response :ok
  end

  test "a page left open cannot change a tube after the scan was confirmed" do
    item = unclear_item
    item.scan_session.confirm_and_merge!(user: users(:marco))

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

  test "skipping a tube in place removes its row and updates the counts" do
    item = scan_items(:item_one)
    unclear_item

    delete scan_item_url(item), as: :turbo_stream
    assert_turbo_stream action: :remove, target: item
    assert_turbo_stream action: :replace, target: "review_actions" do
      assert_select "button", text: "Add all (1)"
    end
    assert_not ScanItem.exists?(item.id)
  end

  test "skipping the last tube in place leaves the empty review" do
    scan_items(:item_one).destroy!
    delete scan_item_url(scan_items(:item_low_conf)), as: :turbo_stream
    assert_turbo_stream action: :replace, target: "scan_review" do
      assert_select "form[action=?]", cancel_scan_session_path(scan_sessions(:pending_scan))
    end
  end

  test "skipping the last tube of a photo leaves the photo to read" do
    scan = scan_sessions(:pending_scan)
    scan.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
    scan_items(:item_one).destroy!

    delete scan_item_url(scan_items(:item_low_conf)), as: :turbo_stream
    assert_turbo_stream action: :replace, target: "scan_review" do
      assert_select "p", text: "Read photo #{scan.id} in Remedium"
    end
  end

  test "a tube that is already in the stock can't be removed from its confirmed scan" do
    item = scan_items(:item_one)
    item.scan_session.confirm_and_merge!(user: users(:marco))

    [ nil, :turbo_stream ].each do |format|
      delete scan_item_url(item), as: format
      assert_redirected_to scan_session_path(item.scan_session)
      assert_equal I18n.t("flash.scan_items.changed_meanwhile"), flash[:alert]
    end
    assert ScanItem.exists?(item.id)
  end

  test "an unclear tube of a confirmed scan can be removed" do
    item = unclear_item
    item.scan_session.confirm_and_merge!(user: users(:marco))

    delete scan_item_url(item), as: :turbo_stream
    assert_turbo_stream action: :remove, target: item
    assert_turbo_stream action: :replace, target: "confirmed_summary"
    assert_not ScanItem.exists?(item.id)
  end

  test "identify adds a tube of a confirmed scan to the stock once and says so" do
    item = left_out_item(remedy_name: "?")

    assert_difference -> { remedies(:belladonna).reload.remaining_granules }, 80 do
      identify item, remedy_name: "Belladona", potency: "30", scale: "CH", brand: "Boiron"
      assert_turbo_stream action: :replace, target: item do
        assert_select "a[href=?]", remedy_path(remedies(:belladonna)), text: "Belladonna 30CH"
        assert_select "li", text: /Granules in stock now: 145/
      end
      assert_turbo_stream action: :replace, target: "confirmed_summary" do
        assert_select "p", text: I18n.t("scan_sessions.show.confirmed_unclear", count: 1), count: 0
      end

      identify item, remedy_name: "Belladonna", potency: "30", scale: "CH"
      assert_redirected_to scan_session_path(item.scan_session)
    end
    assert_not item.reload.unclear?
  end

  test "identify shows what is missing next to its field and keeps what was typed" do
    item = left_out_item(remedy_name: "?")

    assert_no_difference "Remedy.count" do
      identify item, remedy_name: "Sepia", potency: "abc", scale: "", brand: "Cemon"
    end
    assert_turbo_stream status: :unprocessable_entity, action: :replace, target: item do
      assert_select "input[name='scan_item[remedy_name]'][value=Sepia]:not([aria-invalid])"
      assert_select "input[name='scan_item[potency]'][value=abc][aria-invalid=true]"
      assert_select "input[name='scan_item[brand]'][value=Cemon]"
      assert_select "#potency_error_scan_item_#{item.id}", text: I18n.t("scan_sessions.unclear_tube.errors.potency")
      assert_select "#scale_error_scan_item_#{item.id}", text: I18n.t("scan_sessions.unclear_tube.errors.scale")
    end
    assert item.reload.unclear?
  end

  test "identify asks about a partly readable name that was left alone, then accepts it" do
    item = left_out_item(remedy_name: "Testplant")

    identify item, remedy_name: "Testplant", potency: "30", scale: "CH"
    assert_turbo_stream status: :unprocessable_entity, action: :replace, target: item do
      assert_select "p", text: I18n.t("scan_sessions.unclear_tube.errors.remedy_name_uncertain")
      assert_select "input[name=name_checked]"
    end

    patch identify_scan_item_url(item), as: :turbo_stream,
      params: { name_checked: 1, scan_item: { remedy_name: "Testplant", potency: "30", scale: "CH" } }
    assert_response :success
    assert families(:rossi).remedies.exists?(name: "Testplant", potency: "30", scale: "CH")
  end

  test "identify answers with a page when the form was sent without Turbo" do
    item = left_out_item(remedy_name: "?")

    patch identify_scan_item_url(item), params: { scan_item: { remedy_name: "Sepia", potency: "", scale: "CH" } }
    assert_response :unprocessable_entity
    assert_select "main", text: /#{Regexp.escape(I18n.t("flash.scan_items.incomplete"))}/
    assert_select "#scan_item_#{item.id} input[value=Sepia]"
    assert_select "#potency_error_scan_item_#{item.id}"

    patch identify_scan_item_url(item), params: { scan_item: { remedy_name: "Sulphur", potency: "30", scale: "CH" } }
    assert_redirected_to scan_session_path(item.scan_session)
    assert_equal I18n.t("flash.scan_items.added", name: "Sulphur 30CH"), flash[:notice]
  end

  test "without Turbo too, a correct name the dictionary lacks can be saved on the second try" do
    item = left_out_item(remedy_name: "Rescue Complex")
    other = item.scan_session.scan_items.create!(remedy_name: "Vomica", unclear: true)
    fields = { remedy_name: "Rescue Complex", potency: "30", scale: "CH" }

    patch identify_scan_item_url(item), params: { scan_item: fields }
    assert_response :unprocessable_entity
    assert_select "#scan_item_#{item.id} p", text: I18n.t("scan_sessions.unclear_tube.errors.remedy_name_uncertain")
    assert_select "#scan_item_#{other.id} input[name=name_checked]", count: 0
    checked = css_select("#scan_item_#{item.id} input[name=name_checked]").sole["value"]

    patch identify_scan_item_url(item), params: { name_checked: checked, scan_item: fields }
    assert_redirected_to scan_session_path(item.scan_session)
    assert families(:rossi).remedies.exists?(name: "Rescue Complex", potency: "30", scale: "CH")
  end

  test "a tube of a scan still under review is not identified here" do
    item = unclear_item

    [ nil, :turbo_stream ].each do |format|
      patch identify_scan_item_url(item), params: { scan_item: { potency: "", scale: "CH" } }, as: format
      assert_redirected_to scan_session_path(item.scan_session)
    end
    assert item.reload.unclear?
  end

  test "tenant isolation: cannot identify another family's scan item" do
    foreign = scan_items(:bianchi_item)
    foreign.update!(unclear: true)
    foreign.scan_session.update!(status: :confirmed)

    assert_no_difference "Remedy.count" do
      identify foreign, remedy_name: "Sulphur", potency: "30", scale: "CH"
    end
    assert_response :not_found
    assert foreign.reload.unclear?
  end

  private

  def identify(item, **fields)
    patch identify_scan_item_url(item), params: { scan_item: fields }, as: :turbo_stream
  end

  # An unclear tube of a scan that was confirmed without it.
  def left_out_item(**attributes)
    unclear_item(estimated_granules: 80, **attributes).tap { |item| item.scan_session.confirm_and_merge!(user: users(:marco)) }
  end

  def unclear_item(**attributes)
    scan_sessions(:pending_scan).scan_items.create!({ remedy_name: "Sulphur", brand: "Boiron", unclear: true }.merge(attributes))
  end

  # Like the inline editor, which always sends every field of the row as text.
  def save_row(item, **edits)
    row = %w[remedy_name potency scale tube_type brand estimated_granules].index_with { |field| item[field].to_s }
    patch scan_item_url(item), params: { scan_item: row.merge(edits.stringify_keys) }, as: :json
  end
end
