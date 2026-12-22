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
    { scale: "Q", potency: "abc", remedy_name: "", tube_type: "pills", estimated_granules: 0, confidence: 2, brand: "B" * 101 }.each do |field, value|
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
      end
    end
    assert_equal "9", foreign.reload.potency
  end

  private

  def item_path = "/scans/#{@scan.id}/items/#{@item.id}"

  def assert_not_reviewable
    assert_response :conflict
    assert_equal "scan_not_reviewable", error["code"]
  end
end
