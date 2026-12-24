require "test_helper"

class ScanSessionTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    @user = users(:marco)
  end

  test "a photo is judged by its bytes, not by the type the sender claims" do
    session = scan_with_upload("<html>not a photo</html>")
    refute session.valid?
    assert_match(/JPEG|PNG|WEBP|HEIC/, session.errors[:image].join)
  end

  test "rejects oversized image" do
    original = ScanSession::MAX_IMAGE_BYTES
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, 10)

    session = scan_with_upload("x" * 50)
    refute session.valid?
    assert_match(/smaller than/, session.errors[:image].join)
  ensure
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, original)
  end

  test "refuses a photo that would take too much memory to open, and one that can't be opened" do
    session = scan_with_upload(Vips::Image.black(15_000, 15_000).jpegsave_buffer(Q: 20))
    assert_no_difference("ActiveStorage::Blob.count") { refute session.save }
    assert_match(/too many pixels/, session.errors[:image].join)

    session = scan_with_upload(jpeg.first(20))
    refute session.valid?
    assert_match(/can't be opened/, session.errors[:image].join)
  end

  test "stores an accepted photo unchanged" do
    session = scan_with_upload(jpeg)
    session.save!
    assert_equal jpeg, ScanSession.find(session.id).image.download
  end

  test "to_read are the photos under review without any tube, to_review the scans with tubes" do
    unread = scan_with_photo(:pending_review)
    read = scan_with_photo(:pending_review)
    read.scan_items.create!(remedy_name: "?", unclear: true)
    without_photo = @family.scan_sessions.create!(user: @user, source: :api, status: :pending_review)
    others = %i[processing confirmed cancelled failed].map { |status| scan_with_photo(status) }

    assert_equal [ unread ], @family.scan_sessions.to_read
    assert unread.to_read?
    [ read, without_photo, *others ].each { |session| refute session.to_read?, session.status }
    assert_equal [ scan_sessions(:pending_scan), read ].sort_by(&:id), @family.scan_sessions.to_review.sort_by(&:id)

    assert_equal 1, @family.scan_sessions.to_read.order(created_at: :desc).with_attached_image.count
  end

  test "would_add tells per remedy what a confirm then really does" do
    remedies(:nux_vomica).finish!(user: @user)
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    add_tube(session, "Sulphur", granules: 40)
    add_tube(session, "Belladona", granules: 80)
    add_tube(session, "Sepia", unclear: true)
    add_tube(session, "Sulphur", granules: 60)
    add_tube(session, "Nux Vomica", potency: "200", scale: "K", granules: 80)
    add_tube(session, "Belladonna", brand: "Boiron")

    expected = [
      { remedy: nil, display_name: "Sulphur 30CH", tubes: 2, granules: 100, stock_now: 0, stock_after: 100 },
      { remedy: remedies(:belladonna), display_name: "Belladonna 30CH", tubes: 2, granules: 160, stock_now: 65, stock_after: 225 },
      { remedy: nil, display_name: "Nux Vomica 200K", tubes: 1, granules: 80, stock_now: 0, stock_after: 80 }
    ]
    would_add = session.would_add
    assert_equal expected, would_add
    assert_equal session.known_items.size, would_add.select { |entry| entry[:remedy] }.sum { |entry| entry[:tubes] }

    assert_equal 5, session.confirm_and_merge!(user: users(:marco)).size
    stock = @family.remedies.index_by(&:display_name)
    assert_equal expected.map { |entry| entry[:stock_after] },
      expected.map { |entry| stock.fetch(entry[:display_name]).remaining_granules }
    refute stock.key?("Sepia Officinalis 30CH")
  end

  test "confirming only the new tubes does what would_add says for remedies that are not owned" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    add_tube(session, "Belladonna", granules: 80)
    add_tube(session, "Sulphur", granules: 40)

    fresh = session.would_add.reject { |entry| entry[:remedy] }
    merged = session.confirm_and_merge!(user: users(:marco), only_new: true)
    assert_equal fresh.map { |entry| entry.values_at(:display_name, :stock_after) },
      merged.map { |remedy| [ remedy.display_name, remedy.remaining_granules ] }
    assert_equal 65, remedies(:belladonna).reload.remaining_granules
  end

  test "would_add doesn't take another family's remedy for the own one" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    add_tube(session, "Arnica Montana", potency: "9", granules: 80)
    assert_equal [ nil, 0, 80 ], session.would_add.sole.values_at(:remedy, :stock_now, :stock_after)
  end

  test "would_add asks the database no more for many tubes than for one" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    add_tube(session, "Belladonna", granules: 80)
    few = count_queries { ScanSession.find(session.id).would_add }
    %w[Sulphur Sepia Bryonia Belladonna].each { |name| add_tube(session, name, granules: 80) }

    assert_equal few, count_queries { ScanSession.find(session.id).would_add }
  end

  test "a failed scan takes no items" do
    session = scan_with_photo(:failed)
    assert_raises(ScanSession::NotReviewable) do
      session.add_items!([ { "remedy_name" => "Sulphur", "potency" => "30", "scale" => "CH" } ])
    end
    assert session.reload.failed?
  end

  test "cancel_unmerged! never undoes a confirm that was faster" do
    session = scan_sessions(:pending_scan)
    stale = ScanSession.find(session.id)
    session.confirm_and_merge!(user: users(:marco))

    assert stale.pending_review?
    refute stale.cancel_unmerged!
    assert session.reload.confirmed?
  end

  test "confirm_and_merge! is idempotent: a second confirm on the same object returns false and does not double-merge" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    session.scan_items.create!(remedy_name: "Testscan Remedyone", potency: "30", scale: "CH", brand: "Boiron", confidence: 0.9, estimated_granules: 40, corrected: false)

    assert session.confirm_and_merge!(user: users(:marco))
    remedy = @family.remedies.find_by!(name: RemedyNormalizer.normalize("Testscan Remedyone"), potency: "30", scale: "CH")
    assert_equal 40, remedy.remaining_granules

    refute session.confirm_and_merge!(user: users(:marco)), "re-confirming an already-confirmed session must return false"
    assert_equal 40, remedy.reload.remaining_granules, "second confirm must not re-merge granules"
    assert_equal 1, @family.remedies.where(name: remedy.name, potency: "30", scale: "CH").count
  end

  test "confirm_and_merge! loses the CAS race to a concurrent confirm on a separate Ruby object and does not double-merge" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    session.scan_items.create!(remedy_name: "Testscan Remedytwo", potency: "30", scale: "CH", brand: "Boiron", confidence: 0.9, estimated_granules: 55, corrected: false)

    # A second in-memory copy of the same row, standing in for a concurrent
    # request (e.g. web confirm racing a Telegram confirm) that read the row
    # while it was still pending_review.
    racer = ScanSession.find(session.id)

    assert session.confirm_and_merge!(user: users(:marco))
    assert racer.pending_review?, "racer's copy is intentionally stale to simulate the race"

    refute racer.confirm_and_merge!(user: users(:marco)), "the CAS must fail because the row was already claimed"
    assert racer.confirmed?, "confirm_and_merge! reloads the record even when it loses the CAS"

    remedy = @family.remedies.find_by!(name: RemedyNormalizer.normalize("Testscan Remedytwo"), potency: "30", scale: "CH")
    assert_equal 55, remedy.remaining_granules, "the losing racer must not have merged a second time"
  end

  test "the stock a scan adds is credited to whoever confirms it, not to its author" do
    session = @family.scan_sessions.create!(user: users(:sofia), source: :telegram, status: :pending_review)
    add_tube(session, "Belladonna")
    unclear = add_tube(session, "Belladonna", unclear: true, potency: nil)

    session.confirm_and_merge!(user: @user)
    unclear.reload.identify!({ "potency" => "30" }, user: @user)
    assert_equal [ @user, @user ], remedies(:belladonna).inventory_adjustments.restock.map(&:user)
  end

  test "confirm_and_merge! leaves unclear tubes out, whatever the mode" do
    [ false, true ].each do |only_new|
      session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
      session.scan_items.create!(remedy_name: "Sulphur", potency: "30", scale: "CH", estimated_granules: 40)
      session.scan_items.create!(remedy_name: "Sepia", potency: "30", scale: "CH", estimated_granules: 40, unclear: true)
      session.scan_items.create!(remedy_name: "Sulphur", estimated_granules: 40)

      expected = only_new ? [] : [ "Sulphur 30CH" ]
      assert_equal expected, session.confirm_and_merge!(user: users(:marco), only_new: only_new).map(&:display_name)
      assert_equal 2, session.unclear_items.size
    end
    assert_equal [ 40 ], @family.remedies.where(name: [ "Sulphur", "Sepia Officinalis" ]).pluck(:remaining_granules)
  end

  test "confirm_and_merge! includes a tube identified after its items were loaded" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    item = session.scan_items.create!(remedy_name: "Sulphur", estimated_granules: 40)
    assert_equal [ item ], session.unclear_items

    assert_nil ScanItem.find(item.id).identify!({ "potency" => "30", "scale" => "CH" }, user: users(:marco))
    assert_equal [ "Sulphur 30CH" ], session.confirm_and_merge!(user: users(:marco)).map(&:display_name)
  end

  test "a tube of a finished remedy is not known, an empty but not finished one is" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    session.scan_items.create!(remedy_name: "Nux Vomica", potency: "200", scale: "K")
    empty = session.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH")
    remedies(:nux_vomica).finish!(user: @user)
    remedies(:belladonna).update!(remaining_granules: 0)

    assert_equal [ empty ], session.known_items
  end

  test "known_items never contains an unclear tube" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    known = session.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH")
    doubtful = session.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH", unclear: true)
    partial = session.scan_items.create!(remedy_name: "Belladonna")

    assert_equal [ known ], session.known_items
    assert_equal [ known ], session.clear_items
    assert_equal [ doubtful, partial ], session.unclear_items.sort_by(&:id)
  end

  private

  # Lazy: libvips must not start before the parallel workers fork.
  def jpeg = @jpeg ||= Vips::Image.black(40, 20).jpegsave_buffer

  def scan_with_upload(bytes)
    @family.scan_sessions.build(user: @user, source: :web, status: :pending_review).tap do |session|
      session.image.attach(io: StringIO.new(bytes), filename: "tray.jpg", content_type: "image/jpeg")
    end
  end

  def scan_with_photo(status) = scan_with_upload(jpeg).tap { |session| session.update!(status: status) }

  def add_tube(session, name, potency: "30", scale: "CH", granules: nil, **attributes)
    session.scan_items.create!(remedy_name: name, potency: potency, scale: scale, estimated_granules: granules, **attributes)
  end

  def count_queries(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:cached] || payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end
end
