require "test_helper"

class ScanSessionTest < ActiveSupport::TestCase
  setup do
    @family = families(:rossi)
    @user = users(:marco)
  end

  test "rejects non-image content type" do
    session = @family.scan_sessions.build(user: @user, source: :web, status: :processing)
    session.image.attach(io: StringIO.new("not-an-image"), filename: "evil.html", content_type: "text/html")
    refute session.valid?
    assert_match(/JPEG|PNG|WEBP|HEIC/, session.errors[:image].join)
  end

  test "rejects oversized image" do
    session = @family.scan_sessions.build(user: @user, source: :web, status: :processing)
    session.image.attach(io: StringIO.new("x" * 50), filename: "big.jpg", content_type: "image/jpeg")

    original = ScanSession::MAX_IMAGE_BYTES
    ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
    ScanSession.const_set(:MAX_IMAGE_BYTES, 10)
    begin
      refute session.valid?
      assert_match(/smaller than/, session.errors[:image].join)
    ensure
      ScanSession.send(:remove_const, :MAX_IMAGE_BYTES)
      ScanSession.const_set(:MAX_IMAGE_BYTES, original)
    end
  end

  test "accepts valid jpeg under size limit" do
    session = @family.scan_sessions.build(user: @user, source: :web, status: :processing)
    session.image.attach(io: StringIO.new("fake-jpeg-bytes"), filename: "tube.jpg", content_type: "image/jpeg")
    assert session.valid?, session.errors.full_messages.join(", ")
  end

  test "has failed status" do
    assert_includes ScanSession.statuses.keys, "failed"
  end

  test "restart_processing! is claimed by only one of two racing retries" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :failed)
    session.image.attach(io: StringIO.new("fake-jpeg-bytes"), filename: "tube.jpg", content_type: "image/jpeg")
    racer = ScanSession.find(session.id)

    assert session.restart_processing!
    assert racer.failed?, "racer's copy is intentionally stale to simulate the race"
    refute racer.restart_processing!
    assert session.reload.processing?
  end

  test "confirm_and_merge! is idempotent: a second confirm on the same object returns false and does not double-merge" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    session.scan_items.create!(remedy_name: "Testscan Remedyone", potency: "30", scale: "CH", brand: "Boiron", confidence: 0.9, estimated_granules: 40, corrected: false)

    assert session.confirm_and_merge!
    remedy = @family.remedies.find_by!(name: RemedyNormalizer.normalize("Testscan Remedyone"), potency: "30", scale: "CH")
    assert_equal 40, remedy.remaining_granules

    refute session.confirm_and_merge!, "re-confirming an already-confirmed session must return false"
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

    assert session.confirm_and_merge!
    assert racer.pending_review?, "racer's copy is intentionally stale to simulate the race"

    refute racer.confirm_and_merge!, "the CAS must fail because the row was already claimed"
    assert racer.confirmed?, "confirm_and_merge! reloads the record even when it loses the CAS"

    remedy = @family.remedies.find_by!(name: RemedyNormalizer.normalize("Testscan Remedytwo"), potency: "30", scale: "CH")
    assert_equal 55, remedy.remaining_granules, "the losing racer must not have merged a second time"
  end

  test "confirm_and_merge! leaves unclear tubes out, whatever the mode" do
    [ false, true ].each do |only_new|
      session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
      session.scan_items.create!(remedy_name: "Sulphur", potency: "30", scale: "CH", estimated_granules: 40)
      session.scan_items.create!(remedy_name: "Sepia", potency: "30", scale: "CH", estimated_granules: 40, unclear: true)
      session.scan_items.create!(remedy_name: "Sulphur", estimated_granules: 40)

      expected = only_new ? [] : [ "Sulphur 30CH" ]
      assert_equal expected, session.confirm_and_merge!(only_new: only_new).map(&:display_name)
      assert_equal 2, session.unclear_items.size
    end
    assert_equal [ 40 ], @family.remedies.where(name: [ "Sulphur", "Sepia Officinalis" ]).pluck(:remaining_granules)
  end

  test "confirm_and_merge! includes a tube identified after its items were loaded" do
    session = @family.scan_sessions.create!(user: @user, source: :web, status: :pending_review)
    item = session.scan_items.create!(remedy_name: "Sulphur", estimated_granules: 40)
    assert_equal [ item ], session.unclear_items

    assert_nil ScanItem.find(item.id).identify!("potency" => "30", "scale" => "CH")
    assert_equal [ "Sulphur 30CH" ], session.confirm_and_merge!.map(&:display_name)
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
end
