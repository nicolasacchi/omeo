require "test_helper"
require "api_test_helper"

class Api::V1::UnclearTubesTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    @scan = scan_sessions(:pending_scan)
  end

  test "lists the unclear tubes with their scan, newest scan first" do
    older = unclear_tube(@scan, note: "green cap", scale: "CH")
    @scan.confirm_and_merge!(user: users(:marco))
    newer = new_scan(:pending_review)
    newer.image.attach(io: StringIO.new("fake-jpeg"), filename: "tray.jpg", content_type: "image/jpeg")
    tubes = [ unclear_tube(newer), unclear_tube(newer) ]

    api :get, "/unclear-tubes", token: api_token(access: :read)
    assert_response :success
    assert_equal [ *tubes.map(&:id), older.id ], data.map { |tube| tube["id"] }
    assert_equal(
      { "id" => older.id, "remedy_name" => "Vomica", "potency" => nil, "scale" => "CH", "brand" => nil, "tube_type" => nil,
        "estimated_granules" => nil, "confidence" => nil, "known" => false, "unclear" => true, "note" => "green cap",
        "scan" => { "id" => @scan.id, "status" => "confirmed", "has_image" => false, "created_at" => @scan.created_at.iso8601 } },
      data.last
    )
    assert data.first["scan"]["has_image"]

    api :get, "/unclear-tubes", params: { per_page: 2, page: 2 }
    assert_equal [ older.id ], data.map { |tube| tube["id"] }
    assert_equal({ "page" => 2, "per_page" => 2, "pages" => 2, "total" => 3 }, response.parsed_body["meta"])
  end

  test "leaves out other families, other scan statuses and items merged long ago" do
    unclear_tube(scan_sessions(:bianchi_scan))
    %i[processing cancelled failed].each { |status| unclear_tube(new_scan(status)) }
    # Merged before the flag existed, with an assumed potency.
    scan_items(:item_one).update_columns(potency: nil)
    @scan.update_column(:status, :confirmed)

    api :get, "/unclear-tubes"
    assert_response :success
    assert_empty data
  end

  test "needs no extra queries per tube" do
    unclear_tube(@scan)
    api :get, "/unclear-tubes"
    before = count_queries { api :get, "/unclear-tubes" }

    3.times { unclear_tube(new_scan(:confirmed)) }
    assert_equal before, count_queries { api :get, "/unclear-tubes" }
    assert_equal 4, data.size
  end

  private

  def new_scan(status)
    families(:rossi).scan_sessions.create!(user: users(:marco), status: status, created_at: 1.hour.from_now)
  end

  def unclear_tube(scan, **attributes)
    scan.scan_items.create!(remedy_name: "Vomica", **attributes)
  end

  def count_queries(&block)
    count = 0
    ActiveSupport::Notifications.subscribed(->(*) { count += 1 }, "sql.active_record", &block)
    count
  end
end
