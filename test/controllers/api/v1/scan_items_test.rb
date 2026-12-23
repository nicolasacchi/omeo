require "test_helper"
require "api_test_helper"

class Api::V1::ScanItemsTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  BELLADONNA = { remedy_name: "Belladonna", potency: "30", scale: "CH" }.freeze

  setup do
    @scan = scan_sessions(:pending_scan)
    @item = scan_items(:item_one)
  end

  test "append adds the items to the scan" do
    api :post, "/scans/#{@scan.id}/items", params: { items: [ BELLADONNA ] }
    assert_response :success
    assert_equal [ 3, 1 ], data.values_at("item_count", "known_count")
    assert_equal [ "Belladonna", 80, true ], data["items"].last.values_at("remedy_name", "estimated_granules", "known")
  end

  test "append is all or nothing" do
    [ [ BELLADONNA, BELLADONNA.merge(scale: "Q") ], [], nil, "Belladonna" ].each do |items|
      assert_no_difference("ScanItem.count") { api :post, "/scans/#{@scan.id}/items", params: { items: items } }
      assert_response :unprocessable_entity
    end

    api :post, "/scans/#{@scan.id}/items", params: { items: [ BELLADONNA, BELLADONNA.merge(scale: "Q") ] }
    assert_equal [ "items[1].scale" ], error["details"].keys
  end

  test "a scan never exceeds 100 items" do
    assert_no_difference("ScanItem.count") do
      api :post, "/scans/#{@scan.id}/items", params: { items: [ BELLADONNA ] * 99 }
    end
    assert_response :unprocessable_entity
    assert_equal [ "items" ], error["details"].keys

    api :post, "/scans/#{@scan.id}/items", params: { items: [ BELLADONNA ] * 98 }
    assert_response :success
    assert_equal 100, data["item_count"]
  end

  test "update changes and normalizes only the given fields" do
    api :patch, item_path, params: { potency: "10", scale: "MK" }
    assert_response :success
    @item.reload
    assert_equal [ "Pulsatilla", "XMK", "K", "Boiron", 80, 0.95 ],
      @item.values_at(:remedy_name, :potency, :scale, :brand, :estimated_granules, :confidence)
    assert @item.corrected?

    api :patch, item_path, params: { remedy_name: "belladona", brand: nil }
    assert_response :success
    assert_equal [ "Belladonna", nil, "XMK" ], @item.reload.values_at(:remedy_name, :brand, :potency)
  end

  test "update names the bad field and changes nothing" do
    { note: "n" * 201, unclear: "maybe", scale: "Q", potency: "abc", remedy_name: "", tube_type: "pills", estimated_granules: 0, confidence: 2, brand: "B" * 101 }.each do |field, value|
      api :patch, item_path, params: { field => value }
      assert_response :unprocessable_entity, field.to_s
      assert_equal [ field.to_s ], error["details"].keys
    end
    refute @item.reload.corrected?
  end

  test "destroy removes the item" do
    api :delete, item_path
    assert_response :success
    assert_equal 1, data["item_count"]
    refute ScanItem.exists?(@item.id)
  end

  test "items are frozen unless the scan is pending review" do
    (ScanSession.statuses.keys - [ "pending_review" ]).each do |status|
      @scan.update_column(:status, status)
      assert_no_difference "ScanItem.count" do
        api :post, "/scans/#{@scan.id}/items", params: { items: [ BELLADONNA ] }
        assert_not_reviewable
        api :delete, item_path
        assert_not_reviewable
      end
      api :patch, item_path, params: { potency: "200" }
      assert_not_reviewable
      assert_equal "30", @item.reload.potency
    end
  end

  test "adding items to a failed scan with a photo opens it for review" do
    failed = failed_scan_with_photo

    api :post, "/scans/#{failed.id}/items", params: { items: [ BELLADONNA.merge(scale: "Q") ] }
    assert_response :unprocessable_entity
    assert failed.reload.failed?

    api :post, "/scans/#{failed.id}/items", params: { items: [ BELLADONNA ] }
    assert_response :success
    assert_equal [ "pending_review", 1 ], data.values_at("status", "item_count")

    api :post, "/scans/#{failed.id}/confirm", params: { mode: "all" }
    assert_response :success
    assert_equal 65 + 80, remedies(:belladonna).reload.remaining_granules
  end

  test "a failed scan that is being analysed again takes no items" do
    failed = failed_scan_with_photo
    stale = ScanSession.find(failed.id)
    assert failed.restart_processing!

    assert_no_difference "ScanItem.count" do
      assert_raises(ScanSession::NotReviewable) { stale.add_items!([ BELLADONNA.stringify_keys ]) }
    end
    assert failed.reload.processing?
  end

  test "a change that raced a confirm is refused" do
    stale = ScanSession.find(@scan.id)
    @scan.confirm_and_merge!

    assert stale.pending_review?
    assert_no_difference "ScanItem.count" do
      assert_raises(ScanSession::NotReviewable) { stale.add_items!([ BELLADONNA.stringify_keys ]) }
      assert_raises(ScanSession::NotReviewable) { stale.while_reviewable! { @item.destroy! } }
    end
  end

  test "another family's scan and items are not found" do
    foreign = scan_items(:bianchi_item)
    own_scan = "/scans/#{@scan.id}/items/#{foreign.id}"
    foreign_scan = "/scans/#{foreign.scan_session_id}/items"

    assert_no_difference "ScanItem.count" do
      api :post, foreign_scan, params: { items: [ BELLADONNA ] }
      assert_response :not_found
      [ own_scan, "#{foreign_scan}/#{foreign.id}" ].each do |path|
        api :patch, path, params: { potency: "200" }
        assert_response :not_found
        api :delete, path
        assert_response :not_found
        api :post, "#{path}/identify", params: { potency: "200" }
        assert_response :not_found
      end
    end
    assert_equal "9", foreign.reload.potency
  end

  test "completing an unclear tube clears the flag" do
    unclear = unclear_item
    api :patch, item_path(unclear), params: { potency: "30", scale: "CH" }
    assert_response :success
    assert_equal [ "30", "CH", false, "green cap" ],
      data["items"].last.values_at("potency", "scale", "unclear", "note")
    assert_equal 0, data["unclear_count"]
  end

  test "an explicit unclear survives completing the tube" do
    api :patch, item_path(unclear_item), params: { potency: "30", scale: "CH", unclear: true }
    assert_response :success
    assert_equal [ "30", "CH", true ], data["items"].last.values_at("potency", "scale", "unclear")
  end

  test "a complete tube marked unclear keeps its potency and is not merged" do
    api :patch, item_path, params: { unclear: true, note: "name in doubt" }
    assert_response :success
    assert_equal [ "Pulsatilla", "30", "CH", true, "name in doubt" ],
      item_data.values_at("remedy_name", "potency", "scale", "unclear", "note")

    api :post, "/scans/#{@scan.id}/confirm", params: { mode: "all" }
    assert_equal [ "Unknown 200K" ], data["added"].map { |remedy| remedy["display_name"] }
  end

  test "clearing the potency makes the tube unclear" do
    api :patch, item_path, params: { potency: nil }
    assert_response :success
    assert_equal [ nil, "CH", true ], item_data.values_at("potency", "scale", "unclear")

    api :patch, item_path, params: { unclear: false }
    assert_response :success
    assert item_data["unclear"], "an incomplete tube can't be clear"
  end

  test "a confirmed scan takes further unclear tubes, but no clear ones" do
    @scan.confirm_and_merge!
    unclear = { remedy_name: "Vomica", unclear: true, note: "green cap" }

    assert_no_difference "ScanItem.count" do
      api :post, "/scans/#{@scan.id}/items", params: { items: [ unclear, BELLADONNA ] }
    end
    assert_not_reviewable

    api :post, "/scans/#{@scan.id}/items", params: { items: [ unclear, BELLADONNA.merge(unclear: true) ] }
    assert_response :success
    assert_equal [ "confirmed", 4, 2 ], data.values_at("status", "item_count", "unclear_count")
    assert_equal 65, remedies(:belladonna).reload.remaining_granules
  end

  test "the 100 items include the unclear ones of a confirmed scan" do
    @scan.confirm_and_merge!
    assert_no_difference "ScanItem.count" do
      api :post, "/scans/#{@scan.id}/items", params: { items: [ { remedy_name: "?", unclear: true } ] * 99 }
    end
    assert_response :unprocessable_entity
    assert_equal [ "items" ], error["details"].keys
  end

  test "only the unclear tubes of a confirmed scan can be removed" do
    unclear = unclear_item
    @scan.confirm_and_merge!

    api :delete, item_path
    assert_not_reviewable
    assert ScanItem.exists?(@item.id)

    api :delete, item_path(unclear)
    assert_response :success
    assert_equal [ 2, 0 ], data.values_at("item_count", "unclear_count")
  end

  test "identifying a tube of a confirmed scan adds it to the stock once" do
    unclear = unclear_item(remedy_name: "Bella")
    @scan.confirm_and_merge!

    identify unclear, remedy_name: "Belladona", potency: "30CH", brand: "Unda", estimated_granules: 40
    assert_response :success
    assert_equal [ remedies(:belladonna).id, "Belladonna 30CH", 65 + 40 ],
      data["remedy"].values_at("id", "display_name", "remaining_granules")
    assert_equal [ "confirmed", 0 ], data["scan"].values_at("status", "unclear_count")
    assert_equal [ "Belladonna", "30", "CH", "Unda", false, true ],
      data["scan"]["items"].last.values_at("remedy_name", "potency", "scale", "brand", "unclear", "known")
    assert_equal 65 + 40, remedies(:belladonna).reload.remaining_granules

    identify unclear, potency: "30", scale: "CH"
    assert_response :conflict
    assert_equal "item_not_unclear", error["code"]
    assert_equal 65 + 40, remedies(:belladonna).reload.remaining_granules
  end

  test "a tube identified during the review is added by the confirm, once" do
    unclear = unclear_item(remedy_name: "Belladonna")

    identify unclear, potency: "30", scale: "CH"
    assert_response :success
    assert_nil data.fetch("remedy")
    assert_equal [ "pending_review", 0 ], data["scan"].values_at("status", "unclear_count")
    assert_equal 65, remedies(:belladonna).reload.remaining_granules

    api :post, "/scans/#{@scan.id}/confirm", params: { mode: "all" }
    assert_response :success
    assert_equal 65 + 80, remedies(:belladonna).reload.remaining_granules
  end

  test "identify names what is still missing or invalid" do
    unclear = unclear_item(remedy_name: "?")
    @scan.confirm_and_merge!

    {
      { remedy_name: "Sulphur", scale: "CH" } => [ "potency" ],
      { potency: "30", scale: "CH" } => [ "remedy_name" ],
      {} => [ "potency", "remedy_name", "scale" ],
      { remedy_name: "Sulphur", potency: "30", scale: "CH", tube_type: "pills" } => [ "tube_type" ]
    }.each do |changes, fields|
      identify unclear, **changes
      assert_response :unprocessable_entity, changes.inspect
      assert_equal fields, error["details"].keys.sort
    end
    assert_equal [ "?", nil, nil, true ], unclear.reload.values_at(:remedy_name, :potency, :scale, :unclear)
  end

  test "identify is refused on a cancelled scan" do
    unclear = unclear_item
    @scan.cancel_unmerged!
    identify unclear, potency: "30", scale: "CH"
    assert_not_reviewable
    assert unclear.reload.unclear?
  end

  private

  def failed_scan_with_photo
    families(:rossi).scan_sessions.create!(user: users(:marco), status: :failed).tap do |scan|
      scan.image.attach(io: StringIO.new("fake-jpeg"), filename: "tray.jpg", content_type: "image/jpeg")
    end
  end

  def item_path(item = @item) = "/scans/#{@scan.id}/items/#{item.id}"

  def item_data = data["items"].find { |item| item["id"] == @item.id }

  def unclear_item(remedy_name: "Vomica")
    @scan.scan_items.create!(remedy_name: remedy_name, note: "green cap", estimated_granules: 80)
  end

  def identify(item, **changes)
    api :post, "#{item_path(item)}/identify", params: changes
  end

  def assert_not_reviewable
    assert_response :conflict
    assert_equal "scan_not_reviewable", error["code"]
  end
end
