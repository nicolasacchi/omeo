require "test_helper"
require "api_test_helper"

class Api::V1::ScansTest < ActionDispatch::IntegrationTest
  include ApiTestHelper
  include ActiveJob::TestHelper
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
    @original_instance = Vision::Adapter.method(:instance)
    Vision::Adapter.define_singleton_method(:instance) { raise "the vision model must not be called" }
    @scan = scan_sessions(:pending_scan)
  end

  teardown do
    Rails.cache = @original_cache
    Vision::Adapter.define_singleton_method(:instance, @original_instance)
  end

  test "an agent reads the photo itself: upload, add items, confirm the new ones, no vision call" do
    perform_enqueued_jobs do
      upload analyze: "none"
      assert_response :created
      assert_equal [ "pending_review", "api", true, 0, [] ], data.values_at("status", "source", "has_image", "item_count", "items")
      id = data["id"]

      api :post, "/scans/#{id}/items", params: { items: [ BELLADONNA, PULSATILLA ] }
      assert_response :success
      assert_equal [ 2, 1, false ], data.values_at("item_count", "known_count", "retryable")
      assert_equal [ true, false ], data["items"].map { |item| item["known"] }

      assert_difference -> { families(:rossi).remedies.count }, 1 do
        api :post, "/scans/#{id}/confirm", params: { mode: "new" }
      end
      assert_response :success
    end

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
    upload analyze: "none", items: [ PULSATILLA ].to_json
    assert_response :created
    assert_equal [ true, 1, "pending_review" ], data.values_at("has_image", "item_count", "status")
    assert_no_enqueued_jobs only: ProcessScanJob
  end

  test "internal analysis is the default for a photo and runs in the background" do
    assert_enqueued_with(job: ProcessScanJob, queue: "scans") { upload }
    assert_response :created
    assert_equal "processing", data["status"]
  end

  test "refuses items together with an internal analysis, which would replace them" do
    assert_no_difference("ScanSession.count") { upload items: [ PULSATILLA ].to_json }
    assert_response :unprocessable_entity
    assert_equal [ "analyze" ], error["details"].keys
  end

  test "items-only scan" do
    assert_no_enqueued_jobs only: ProcessScanJob do
      api :post, "/scans", params: { items: [ PULSATILLA.merge(brand: "Boiron", tube_type: "globuli", confidence: 0.7), BELLADONNA.merge(estimated_granules: 40) ] }
    end
    assert_response :created
    assert_equal [ false, "pending_review", 2, 1 ], data.values_at("has_image", "status", "item_count", "known_count")

    first, second = data["items"]
    assert_equal(
      { "remedy_name" => "Pulsatilla Nigricans", "potency" => "30", "scale" => "CH", "brand" => "Boiron",
        "tube_type" => "globuli", "estimated_granules" => 200, "confidence" => 0.7, "known" => false,
        "unclear" => false, "note" => nil },
      first.except("id")
    )
    assert_equal [ 40, true ], second.values_at("estimated_granules", "known")
  end

  test "items end up identical to the same tubes read from a photo" do
    readings = [
      { remedy_name: "pulsatilla", potency: "10", scale: "MK", brand: "Boiron", tube_type: "globuli", confidence: 0.9 },
      { remedy_name: "Belladona", potency: "30CH", scale: nil, brand: nil }
    ]
    api :post, "/scans", params: { items: readings }
    assert_response :created
    assert_equal [ %w[XMK K], %w[30 CH] ], data["items"].map { |item| item.values_at("potency", "scale") }

    photo_scan = families(:rossi).scan_sessions.create!(user: users(:marco), status: :processing)
    attach_photo(photo_scan)
    parsed = Vision::BaseAdapter.new.send(:parse_response, readings.to_json)
    vision = Object.new
    vision.define_singleton_method(:analyze) { |_image| parsed }
    Vision::Adapter.define_singleton_method(:instance) { vision }
    ProcessScanJob.perform_now(photo_scan.id)

    ignored = %w[id scan_session_id created_at updated_at]
    assert_equal photo_scan.reload.scan_items.order(:id).map { |item| item.attributes.except(*ignored) },
      ScanSession.find(data["id"]).scan_items.order(:id).map { |item| item.attributes.except(*ignored) }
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

  test "create needs a photo or items, and a known analyze mode" do
    [ {}, { items: [] }, { items: "Belladonna" }, { items: 5 }, { image: "photo.jpg" }, { items: [ BELLADONNA ], analyze: "gpt" } ].each do |params|
      assert_no_difference("ScanSession.count") { api :post, "/scans", params: params }
      assert_includes [ 400, 422 ], response.status, params.inspect
    end
  end

  test "multipart items must be valid JSON" do
    upload analyze: "none", items: "[{"
    assert_response :bad_request
    assert_equal "invalid_json", error["code"]
  end

  test "the photo type is judged from its bytes, not from the client's claim" do
    assert_no_difference "ScanSession.count" do
      upload bytes: "<html>not a photo</html>", analyze: "none"
    end
    assert_response :unprocessable_entity
    assert_equal [ "image" ], error["details"].keys
  end

  test "refuses a photo over the size limit" do
    original = ScanSession::MAX_IMAGE_BYTES
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, 10)
    assert_no_difference("ScanSession.count") { upload analyze: "none" }
    assert_response :unprocessable_entity
    assert_equal [ "image" ], error["details"].keys
  ensure
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, original)
  end

  test "the photo limiter counts internal analyses and retries only" do
    6.times do
      upload analyze: "none"
      assert_response :created
      api :post, "/scans", params: { items: [ BELLADONNA ] }
      assert_response :created
    end

    4.times { upload }
    assert_response :created
    failed = scan_with_photo(:failed)
    api :post, "/scans/#{failed.id}/retry"
    assert_response :success

    assert_no_difference("ScanSession.count") { upload }
    assert_response :too_many_requests
    again = scan_with_photo(:failed)
    api :post, "/scans/#{again.id}/retry"
    assert_response :too_many_requests
    assert again.reload.failed?
  end

  test "the photo limiter shares the web's budget" do
    Rails.cache.write("web_scan_rate:#{users(:marco).id}", ScanSessionsController::SCAN_RATE_LIMIT_PER_MINUTE, raw: true)
    upload
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  end

  test "index lists the family's scans newest first, filtered by status" do
    newer = scan_with_photo(:failed)

    api :get, "/scans"
    assert_response :success
    assert_equal [ newer.id, @scan.id ], data.map { |scan| scan["id"] }
    assert_equal [ 0, true, true ], data.first.values_at("item_count", "has_image", "retryable")
    assert_equal 2, data.last["item_count"]
    refute data.first.key?("items")
    assert_equal 2, response.parsed_body["meta"]["total"]

    api :get, "/scans", params: { status: "failed" }
    assert_equal [ newer.id ], data.map { |scan| scan["id"] }
    api :get, "/scans", params: { status: "lost" }
    assert_response :unprocessable_entity
  end

  test "index needs no extra queries per scan or item" do
    attach_photo(@scan)
    api :get, "/scans"
    before = count_queries { api :get, "/scans" }

    3.times do
      api :post, "/scans", params: { items: [ BELLADONNA, PULSATILLA, { remedy_name: "?", unclear: true } ] }
      attach_photo(ScanSession.find(data["id"]))
      scan_with_photo(:failed)
    end
    api :get, "/scans" # looks into the new photos once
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
        "estimated_granules" => 80, "confidence" => 0.5, "known" => false, "unclear" => true,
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

  test "retry runs the vision model again on a failed or empty scan with a photo" do
    %i[failed pending_review].each do |status|
      scan = scan_with_photo(status)
      assert_enqueued_with(job: ProcessScanJob, args: [ scan.id ]) { api :post, "/scans/#{scan.id}/retry" }
      assert_response :success
      assert_equal "processing", data["status"]
    end

    attach_photo(@scan)
    without_photo = families(:rossi).scan_sessions.create!(user: users(:marco), status: :failed)
    [ @scan, without_photo ].each do |scan|
      assert_no_enqueued_jobs(only: ProcessScanJob) { api :post, "/scans/#{scan.id}/retry" }
      assert_response :conflict
      assert_equal "scan_not_retryable", error["code"]
    end
  end

  test "another family's scan is not found on any route" do
    foreign = scan_sessions(:bianchi_scan)
    attach_photo(foreign)

    [ [ :get, "" ], [ :post, "/retry" ], [ :post, "/confirm" ], [ :post, "/cancel" ] ].each do |method, action|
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
    upload analyze: "none"
    empty = data["id"]
    upload analyze: "none", items: [ PULSATILLA ].to_json
    with_photo = data["id"]
    api :post, "/scans", params: { items: [ PULSATILLA ] }
    without_photo = data["id"]

    sign_in users(:marco)
    get scan_sessions_url
    assert_response :success
    [ empty, with_photo, without_photo ].each { |id| assert_select "a[href=?]", scan_session_path(id), text: /API/ }

    get scan_session_url(empty)
    assert_response :success
    assert_match I18n.t("scan_sessions.show.empty_api"), response.body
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
