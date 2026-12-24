require "test_helper"
require "api_test_helper"

class Api::V1::ScansTest < ActionDispatch::IntegrationTest
  include ApiTestHelper
  include Devise::Test::IntegrationHelpers

  PULSATILLA = { remedy_name: "Pulsatilla", potency: "30", scale: "CH" }.freeze
  BELLADONNA = { remedy_name: "Belladonna", potency: "30", scale: "CH" }.freeze

  # Lazy: libvips must not start before the parallel workers fork.
  def self.jpeg
    @jpeg ||= Vips::Image.black(2000, 1000).jpegsave_buffer(Q: 50)
  end

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @scan = scan_sessions(:pending_scan)
  end

  teardown { Rails.cache = @original_cache }

  test "an agent reads a photo: upload, add items, confirm the new ones" do
    upload
    assert_response :created
    assert_equal [ "pending_review", "api", "test", true, true, 0, [] ],
      data.values_at("status", "source", "via", "has_image", "to_read", "item_count", "items")
    id = data["id"]

    api :post, "/scans/#{id}/items", params: { items: [ BELLADONNA, PULSATILLA ] }
    assert_response :success
    assert_equal [ 2, 1, false ], data.values_at("item_count", "known_count", "to_read")
    assert_equal [ true, false ], data["items"].map { |item| item["known"] }

    assert_difference -> { families(:rossi).remedies.count }, 1 do
      api :post, "/scans/#{id}/confirm", params: { mode: "new" }
    end
    assert_response :success

    added = families(:rossi).remedies.find_by!(name: "Pulsatilla Nigricans", potency: "30", scale: "CH")
    assert_equal(
      [ { "id" => added.id, "display_name" => "Pulsatilla Nigricans 30CH", "remaining_granules" => 80, "total_granules" => 80, "tubes" => 1 } ],
      data["added"]
    )
    assert_equal "confirmed", data["scan"]["status"]
    assert_equal 80, added.remaining_granules
    assert_equal [ 65, 80 ], remedies(:belladonna).reload.values_at(:remaining_granules, :total_granules)
  end

  test "a photo can come with its reading" do
    upload items: [ PULSATILLA ].to_json
    assert_response :created
    assert_equal [ true, false, 1, "pending_review" ], data.values_at("has_image", "to_read", "item_count", "status")
  end

  test "the analyze parameter of an older client changes nothing" do
    [ "internal", "none", "gpt" ].each do |mode|
      upload analyze: mode
      assert_response :created
      assert_equal [ "pending_review", true ], data.values_at("status", "to_read")

      upload analyze: mode, items: [ PULSATILLA ].to_json
      assert_response :created
      assert_equal [ "pending_review", 1 ], data.values_at("status", "item_count")
    end
  end

  test "items-only scan" do
    api :post, "/scans", params: { items: [ PULSATILLA.merge(brand: "Boiron", tube_type: "globuli", confidence: 0.7), BELLADONNA.merge(estimated_granules: 40) ] }
    assert_response :created
    assert_equal [ false, false, "pending_review", 2, 1 ], data.values_at("has_image", "to_read", "status", "item_count", "known_count")

    first, second = data["items"]
    assert_equal(
      { "remedy_name" => "Pulsatilla Nigricans", "potency" => "30", "scale" => "CH", "brand" => "Boiron",
        "tube_type" => "globuli", "estimated_granules" => 200, "confidence" => 0.7, "known" => false,
        "unclear" => false, "note" => nil },
      first.except("id")
    )
    assert_equal [ 40, true ], second.values_at("estimated_granules", "known")
  end

  test "items are stored in the inventory's notation" do
    api :post, "/scans", params: { items: [
      { remedy_name: "pulsatilla", potency: "10", scale: "MK" },
      { remedy_name: "Belladona", potency: "30CH", scale: nil, brand: nil }
    ] }
    assert_response :created
    assert_equal [ [ "Pulsatilla Nigricans", "XMK", "K" ], [ "Belladonna", "30", "CH" ] ],
      data["items"].map { |item| item.values_at("remedy_name", "potency", "scale") }
  end

  test "a scan under review shows what confirming it would add, before anything is written" do
    api :post, "/scans", params: { items: [
      BELLADONNA, PULSATILLA, BELLADONNA.merge(estimated_granules: 40), { remedy_name: "Natrum", unclear: true }
    ] }
    id = data["id"]
    expected = [
      { "remedy_id" => remedies(:belladonna).id, "display_name" => "Belladonna 30CH", "tubes" => 2, "granules" => 120,
        "stock_now" => 65, "stock_after" => 185 },
      { "remedy_id" => nil, "display_name" => "Pulsatilla Nigricans 30CH", "tubes" => 1, "granules" => 80,
        "stock_now" => 0, "stock_after" => 80 }
    ]
    assert_equal expected, data["would_add"]
    api :get, "/scans/#{id}"
    assert_equal expected, data["would_add"]
    assert_equal 65, remedies(:belladonna).reload.remaining_granules

    api :post, "/scans/#{id}/confirm", params: { mode: "all" }
    assert_equal expected.map { |row| row.values_at("display_name", "tubes", "stock_after") },
      data["added"].map { |remedy| remedy.values_at("display_name", "tubes", "remaining_granules") }
    refute data["scan"].key?("would_add")
    api :get, "/scans/#{id}"
    refute data.key?("would_add")
  end

  test "would_add is left out of lists, of photos to read and of cancelled scans" do
    api :get, "/scans"
    refute data.first.key?("would_add")
    upload
    refute data.key?("would_add")
    api :post, "/scans/#{@scan.id}/cancel"
    refute data.key?("would_add")
  end

  test "invalid items are reported per item and field, and nothing is stored" do
    assert_no_difference [ "ScanSession.count", "ScanItem.count" ] do
      api :post, "/scans", params: { items: [
        PULSATILLA,
        { potency: "abc", scale: "CH" },
        PULSATILLA.merge(scale: "Q", estimated_granules: 2001),
        "Belladonna 30CH"
      ] }
    end
    assert_response :unprocessable_entity
    assert_equal "validation_failed", error["code"]
    assert_equal [ "items[1].remedy_name", "items[1].potency", "items[2].scale", "items[2].estimated_granules", "items[3]" ].sort,
      error["details"].keys.sort
  end

  test "at most 100 items" do
    api :post, "/scans", params: { items: [ BELLADONNA ] * 101 }
    assert_response :unprocessable_entity
    assert_equal [ "items" ], error["details"].keys

    api :post, "/scans", params: { items: [ BELLADONNA ] * 100 }
    assert_response :created
    assert_equal 100, data["item_count"]
  end

  test "create needs a photo or items" do
    [ {}, { items: [] }, { items: "Belladonna" }, { items: 5 }, { image: "photo.jpg" } ].each do |params|
      assert_no_difference("ScanSession.count") { api :post, "/scans", params: params }
      assert_includes [ 400, 422 ], response.status, params.inspect
    end
  end

  test "multipart items must be valid JSON" do
    upload items: "[{"
    assert_response :bad_request
    assert_equal "invalid_json", error["code"]
  end

  test "the photo type is judged from its bytes, not from the client's claim" do
    assert_no_difference "ScanSession.count" do
      upload bytes: "<html>not a photo</html>"
    end
    assert_response :unprocessable_entity
    assert_equal [ "image" ], error["details"].keys
  end

  test "refuses a photo that would decode to hundreds of megabytes" do
    huge = Vips::Image.black(15_000, 15_000).jpegsave_buffer(Q: 20)
    assert_no_difference("ScanSession.count") { upload bytes: huge }
    assert_response :unprocessable_entity
    assert_equal [ "image" ], error["details"].keys
  end

  test "refuses a photo over the size limit" do
    original = ScanSession::MAX_IMAGE_BYTES
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, 10)
    assert_no_difference("ScanSession.count") { upload }
    assert_response :unprocessable_entity
    assert_equal [ "image" ], error["details"].keys
  ensure
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, original)
  end

  test "an album of photos passes, a client that never stops doesn't" do
    20.times do
      upload
      assert_response :created
    end
    (Api::V1::ScansController::PHOTOS_PER_HOUR - 20).times { upload }
    assert_response :created

    assert_no_difference("ScanSession.count") { upload }
    assert_response :too_many_requests
    assert_equal "rate_limited", error["code"]
    assert_equal "3600", response.headers["Retry-After"]
    api :post, "/scans", params: { items: [ BELLADONNA ] }
    assert_response :created

    travel 61.minutes
    upload
    assert_response :created
  end

  test "index lists the family's scans newest first, filtered by status" do
    newer = scan_with_photo(:cancelled)

    api :get, "/scans"
    assert_response :success
    assert_equal [ newer.id, @scan.id ], data.map { |scan| scan["id"] }
    assert_equal [ 0, true, false, nil ], data.first.values_at("item_count", "has_image", "to_read", "via")
    assert_equal 2, data.last["item_count"]
    refute data.first.key?("items")
    assert_equal 2, response.parsed_body["meta"]["total"]

    api :get, "/scans", params: { status: "cancelled" }
    assert_equal [ newer.id ], data.map { |scan| scan["id"] }
    api :get, "/scans", params: { status: "lost" }
    assert_response :unprocessable_entity
  end

  test "to_read finds the photos nobody has read yet" do
    unread = scan_with_photo(:pending_review)
    attach_photo(@scan) # has items
    scan_with_photo(:cancelled)
    attach_photo(families(:bianchi).scan_sessions.create!(user: users(:luigi), status: :pending_review))
    families(:rossi).scan_sessions.create!(user: users(:marco), status: :pending_review) # no photo

    api :get, "/scans", params: { to_read: true }
    assert_response :success
    assert_equal [ [ unread.id, true ] ], data.map { |scan| scan.values_at("id", "to_read") }
    assert_equal 1, response.parsed_body["meta"]["total"]

    api :get, "/scans", params: { to_read: false }
    assert_equal 4, data.size
    assert_equal [ unread.id ], data.select { |scan| scan["to_read"] }.map { |scan| scan["id"] }

    api :get, "/scans", params: { to_read: "maybe" }
    assert_response :unprocessable_entity
    assert_equal [ "to_read" ], error["details"].keys
  end

  test "index needs no extra queries per scan or item" do
    attach_photo(@scan)
    api :get, "/scans"
    before = count_queries { api :get, "/scans" }

    3.times do
      api :post, "/scans", params: { items: [ BELLADONNA, PULSATILLA, { remedy_name: "?", unclear: true } ] }
      attach_photo(ScanSession.find(data["id"]))
      scan_with_photo(:pending_review)
    end
    assert_equal before, count_queries { api :get, "/scans" }
    assert_equal [ 0, 1, 0, 1, 0, 1, 0 ], data.map { |scan| scan["known_count"] }
  end

  test "show includes the items" do
    api :get, "/scans/#{@scan.id}"
    assert_response :success
    assert_equal @scan.scan_items.ids.sort, data["items"].map { |item| item["id"] }
  end

  test "confirm all adds stock to known remedies, and only once" do
    api :post, "/scans", params: { items: [ BELLADONNA, BELLADONNA ] }
    id = data["id"]

    api :post, "/scans/#{id}/confirm", params: { mode: "all" }
    assert_response :success
    assert_equal [ [ remedies(:belladonna).id, 65 + 160, 2 ] ],
      data["added"].map { |remedy| remedy.values_at("id", "remaining_granules", "tubes") }
    assert_equal 65 + 160, remedies(:belladonna).reload.remaining_granules

    api :post, "/scans/#{id}/confirm", params: { mode: "all" }
    assert_response :conflict
    assert_equal "scan_not_reviewable", error["code"]
    assert_equal 65 + 160, remedies(:belladonna).reload.remaining_granules
  end

  test "confirm new adds a tube of a finished remedy, which is not known" do
    remedies(:nux_vomica).finish!(user: users(:marco))

    api :post, "/scans", params: { items: [ { remedy_name: "Nux Vomica", potency: "200", scale: "K" } ] }
    assert_equal [ 0, false ], [ data["known_count"], data["items"].sole["known"] ]
    api :get, "/scans"
    assert_equal 0, data.first["known_count"]

    api :post, "/scans/#{data.first["id"]}/confirm", params: { mode: "new" }
    assert_response :success
    assert_equal [ [ remedies(:nux_vomica).id, 80, 80, 1 ] ],
      data["added"].map { |remedy| remedy.values_at("id", "remaining_granules", "total_granules", "tubes") }
  end

  test "a scan can hold tubes nobody could read" do
    api :post, "/scans", params: { items: [
      BELLADONNA,
      { remedy_name: "Natrum", scale: "CH", unclear: true, note: "30 or 200, sticker over the number" },
      BELLADONNA.merge(unclear: true)
    ] }
    assert_response :created
    assert_equal [ 3, 1, 2 ], data.values_at("item_count", "known_count", "unclear_count")
    assert_equal(
      { "remedy_name" => "Natrum", "potency" => nil, "scale" => "CH", "brand" => nil, "tube_type" => "granules",
        "estimated_granules" => 80, "confidence" => nil, "known" => false, "unclear" => true,
        "note" => "30 or 200, sticker over the number" },
      data["items"].second.except("id")
    )
    assert_equal [ true, false, false ], data["items"].map { |item| item["known"] }
  end

  test "a missing potency is refused unless the tube is marked unclear" do
    assert_no_difference "ScanSession.count" do
      api :post, "/scans", params: { items: [ { remedy_name: "Natrum", scale: "CH" }, { remedy_name: "?", unclear: true, note: "n" * 201 } ] }
    end
    assert_response :unprocessable_entity
    assert_equal [ "items[0].potency", "items[1].note" ], error["details"].keys.sort
  end

  test "confirm merges the clear tubes and leaves the unclear ones open" do
    %w[new all].each do |mode|
      api :post, "/scans", params: { items: [ BELLADONNA, PULSATILLA, BELLADONNA.merge(unclear: true), { remedy_name: "Sepia", unclear: true } ] }
      id = data["id"]
      api :post, "/scans/#{id}/confirm", params: { mode: mode }
      assert_response :success
      assert_equal [ "confirmed", 4, 2 ], data["scan"].values_at("status", "item_count", "unclear_count")

      api :get, "/unclear-tubes"
      assert_equal 2, data.count { |tube| tube["scan"]["id"] == id }
    end

    assert_equal 65 + 80, remedies(:belladonna).reload.remaining_granules
    assert_equal 160, families(:rossi).remedies.find_by!(name: "Pulsatilla Nigricans").remaining_granules
    refute families(:rossi).remedies.exists?(name: [ "Sepia", "Sepia Officinalis" ])
  end

  test "a scan with only unclear tubes can be confirmed and adds nothing" do
    api :post, "/scans", params: { items: [ { remedy_name: "?", unclear: true } ] }
    assert_no_difference -> { families(:rossi).remedies.count } do
      api :post, "/scans/#{data["id"]}/confirm", params: { mode: "all" }
    end
    assert_response :success
    assert_equal [ "confirmed", [] ], [ data["scan"]["status"], data["added"] ]
  end

  test "confirm requires a mode and items" do
    [ {}, { mode: "some" } ].each do |params|
      api :post, "/scans/#{@scan.id}/confirm", params: params
      assert_response :unprocessable_entity
      assert_equal [ "mode" ], error["details"].keys
    end

    @scan.scan_items.destroy_all
    api :post, "/scans/#{@scan.id}/confirm", params: { mode: "all" }
    assert_response :unprocessable_entity
    assert @scan.reload.pending_review?
  end

  test "cancel works until the scan is confirmed or cancelled" do
    %i[pending_review processing failed].each do |status|
      @scan.update_column(:status, status)
      api :post, "/scans/#{@scan.id}/cancel"
      assert_response :success
      assert_equal "cancelled", data["status"]
    end

    %i[confirmed cancelled].each do |status|
      @scan.update_column(:status, status)
      api :post, "/scans/#{@scan.id}/cancel"
      assert_response :conflict
      assert_equal "scan_not_reviewable", error["code"]
      assert_equal status.to_s, @scan.reload.status
    end
  end

  test "another family's scan is not found on any route" do
    foreign = scan_sessions(:bianchi_scan)
    attach_photo(foreign)

    [ [ :get, "" ], [ :post, "/confirm" ], [ :post, "/cancel" ] ].each do |method, action|
      api method, "/scans/#{foreign.id}#{action}", params: { mode: "all" }
      assert_response :not_found, action
    end
    assert foreign.reload.pending_review?
    api :get, "/scans"
    refute_includes data.map { |scan| scan["id"] }, foreign.id
  end

  test "a read token can look but not change" do
    token = api_token(access: :read)
    api :get, "/scans/#{@scan.id}", token: token
    assert_response :success
    api :post, "/scans/#{@scan.id}/confirm", params: { mode: "all" }, token: token
    assert_response :forbidden
    assert @scan.reload.pending_review?
  end

  test "the web pages render API scans with and without a photo" do
    upload
    unread = data["id"]
    upload items: [ PULSATILLA ].to_json
    with_photo = data["id"]
    api :post, "/scans", params: { items: [ PULSATILLA ] }
    without_photo = data["id"]

    sign_in users(:marco)
    get scan_sessions_url
    assert_response :success
    [ unread, with_photo, without_photo ].each { |id| assert_select "a[href=?]", scan_session_path(id), text: /API/ }

    get scan_session_url(unread)
    assert_response :success
    assert_select "main", text: /#{Regexp.escape(I18n.t("scan_sessions.empty_review.phrase", number: unread))}/
    get scan_session_url(with_photo)
    assert_select "img[alt=?]", I18n.t("scan_sessions.show.photo_alt")
    assert_select "input[name=remedy_name][value=?]", "Pulsatilla Nigricans"
    get scan_session_url(without_photo)
    assert_response :success
    assert_select "img[alt=?]", I18n.t("scan_sessions.show.photo_alt"), count: 0
    assert_select "input[name=remedy_name][value=?]", "Pulsatilla Nigricans"
  end

  private

  def upload(bytes: self.class.jpeg, **params)
    @upload_token ||= api_token
    file = Rack::Test::UploadedFile.new(StringIO.new(bytes), "image/jpeg", original_filename: "tray.jpg")
    post "/api/v1/scans", params: { image: file, **params }, headers: { "Authorization" => "Bearer #{@upload_token}" }
  end

  def attach_photo(scan)
    scan.image.attach(io: StringIO.new(self.class.jpeg), filename: "tray.jpg", content_type: "image/jpeg")
  end

  def scan_with_photo(status)
    families(:rossi).scan_sessions.create!(user: users(:marco), status: status).tap { |scan| attach_photo(scan) }
  end

  def count_queries(&block)
    count = 0
    ActiveSupport::Notifications.subscribed(->(*) { count += 1 }, "sql.active_record", &block)
    count
  end
end
