require "test_helper"

class ScanSessionsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)

    # MemoryStore so the per-user upload rate limiter can actually count (the
    # test env default is null_store).
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    Rails.cache.clear
  end

  teardown do
    Rails.cache = @original_cache
  end

  test "confirm merges items into inventory and flips status to confirmed" do
    session = scan_sessions(:pending_scan)

    patch confirm_scan_session_url(session)
    assert_response :redirect

    assert_equal "confirmed", session.reload.status
    pulsatilla = families(:rossi).remedies.find_by("name LIKE ?", "%Pulsatilla%")
    assert pulsatilla, "Pulsatilla should have been added to inventory"
    assert_equal 80, pulsatilla.remaining_granules
  end

  test "re-confirming an already-confirmed scan is a no-op (no double-count)" do
    session = scan_sessions(:pending_scan)

    patch confirm_scan_session_url(session)
    pulsatilla = families(:rossi).remedies.find_by("name LIKE ?", "%Pulsatilla%")
    assert_equal 80, pulsatilla.remaining_granules

    # Second confirm must not merge again.
    patch confirm_scan_session_url(session)
    assert_response :redirect
    assert_equal 80, pulsatilla.reload.remaining_granules
    assert_equal "confirmed", session.reload.status
  end

  test "cancel transitions the session to cancelled" do
    session = scan_sessions(:pending_scan)
    patch cancel_scan_session_url(session)
    assert_response :redirect
    assert_equal "cancelled", session.reload.status
  end

  test "show renders the review table with the tube-type column and uploaded photo" do
    session = scan_sessions(:pending_scan)
    session.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")

    get scan_session_url(session)
    assert_response :success
    assert_match(/Type/, response.body)              # tube_type column header
    assert_select "select[name=tube_type]"           # tube_type dropdown rendered
    assert_select "img[alt=?]", "Uploaded remedy tubes" # photo shown for cross-checking
  end

  test "index lists the family's scans newest first with their item counts, and no other family's" do
    older = scan_sessions(:pending_scan)
    older.update_column(:created_at, 2.days.ago)
    newer = families(:rossi).scan_sessions.create!(user: users(:marco), source: :telegram, status: :failed)
    attach_photo(newer)

    get scan_sessions_url
    assert_response :success

    links = css_select("main a[href^='/scans/']").map { |a| a["href"] } - [ new_scan_session_path ]
    assert_equal [ scan_session_path(newer), scan_session_path(older) ], links
    assert_select "a[href=?]", scan_session_path(older), text: /2 tubes/
    assert_select "a[href=?]", scan_session_path(newer), text: /0 tubes/
    assert_select "a[href=?] img", scan_session_path(newer)
  end

  test "index points out the scans with unclear tubes, also those already confirmed, and their total" do
    get scan_sessions_url
    assert_select "main p", text: /still unclear/, count: 0

    2.times { unclear_tube(scan_sessions(:pending_scan)) }
    confirmed = families(:rossi).scan_sessions.create!(user: users(:marco), status: :confirmed)
    unclear_tube(confirmed)
    unclear_tube(families(:rossi).scan_sessions.create!(user: users(:marco), status: :cancelled))
    unclear_tube(scan_sessions(:bianchi_scan))

    get scan_sessions_url
    assert_select "main p", text: /3 tubes are still unclear/ do
      assert_select "a[href=?]", scan_session_path(confirmed)
    end
    assert_select "a[href=?] span", scan_session_path(scan_sessions(:pending_scan)), text: "2 unclear tubes"
    assert_select "a[href=?] span", scan_session_path(confirmed), text: "1 unclear tube"
    assert_select "span", text: /unclear tube/, count: 2
  end

  test "index is paginated" do
    now = Time.current
    ScanSession.insert_all!(Array.new(Pagy::OPTIONS[:limit] + 1) {
      { family_id: families(:rossi).id, user_id: users(:marco).id, status: 4, created_at: now, updated_at: now }
    })

    get scan_sessions_url
    assert_select "main a[href*='page=2']"
    assert_select "a[href=?]", scan_session_path(scan_sessions(:pending_scan)), count: 0
    get scan_sessions_url(page: 2)
    assert_select "a[href=?]", scan_session_path(scan_sessions(:pending_scan)), count: 1

    get scan_sessions_url(page: 999)
    assert_select "[aria-current=page]", text: "2"
    assert_select "a[href=?]", scan_session_path(scan_sessions(:pending_scan)), count: 1

    [ "0", "-1", "abc", "", [ "1" ] ].each do |page|
      get scan_sessions_url(page: page)
      assert_response :success
      assert_select "[aria-current=page]", text: "1"
    end
  end

  test "pagination labels follow the language of each request" do
    now = Time.current
    ScanSession.insert_all!(Array.new(Pagy::OPTIONS[:limit] + 1) {
      { family_id: families(:rossi).id, user_id: users(:marco).id, status: 4, created_at: now, updated_at: now }
    })

    { "it" => "Seguente", "en" => "Next" }.each do |locale, label|
      users(:marco).update!(locale: locale)
      get scan_sessions_url
      assert_select "a[rel=next][aria-label=?]", label
    end
  end

  test "index without scans links to a new scan" do
    families(:rossi).scan_sessions.destroy_all
    get scan_sessions_url
    assert_response :success
    assert_match I18n.t("scan_sessions.index.empty_title"), response.body
    assert_select "main a[href=?]", new_scan_session_path
  end

  test "retry restarts a failed scan and enqueues the job once, even on a double click" do
    session = failed_scan_with_photo

    assert_enqueued_jobs 1, only: ProcessScanJob do
      2.times { patch retry_scan_session_url(session) }
    end
    assert session.reload.processing?
    assert_equal I18n.t("flash.scan_sessions.not_retryable"), flash[:alert]
  end

  test "retry refuses a scan that has items to review" do
    session = scan_sessions(:pending_scan)
    attach_photo(session)

    assert_no_enqueued_jobs only: ProcessScanJob do
      patch retry_scan_session_url(session)
    end
    assert session.reload.pending_review?
    assert_equal I18n.t("flash.scan_sessions.not_retryable"), flash[:alert]
  end

  test "tenant isolation: cannot retry another family's scan session" do
    foreign = failed_scan_with_photo(family: families(:bianchi), user: users(:luigi))

    assert_no_enqueued_jobs only: ProcessScanJob do
      patch retry_scan_session_url(foreign)
    end
    assert_response :not_found
    assert foreign.reload.failed?
  end

  test "retry shares the upload rate limit" do
    session = failed_scan_with_photo
    ScanSessionsController::SCAN_RATE_LIMIT_PER_MINUTE.times { post scan_sessions_url }

    assert_no_enqueued_jobs only: ProcessScanJob do
      patch retry_scan_session_url(session)
    end
    assert_equal I18n.t("flash.scan_sessions.rate_limited"), flash[:alert]
    assert session.reload.failed?
  end

  test "confirm only_new adds the new remedies and leaves existing stock untouched" do
    session = scan_with_known_and_new_items

    patch confirm_scan_session_url(session), params: { only_new: 1 }

    assert session.reload.confirmed?
    assert_equal 65, remedies(:belladonna).reload.remaining_granules
    assert_equal 80, remedies(:belladonna).total_granules
    assert families(:rossi).remedies.exists?(name: "Pulsatilla Nigricans", potency: "30", scale: "CH")
    assert_equal I18n.t("flash.scan_sessions.confirmed", added: 1), flash[:notice]
  end

  test "confirm only_new adds a tube of a finished remedy" do
    remedies(:nux_vomica).finish!(user: users(:marco))
    session = scan_with_known_and_new_items
    session.scan_items.create!(remedy_name: "Nux Vomica", potency: "200", scale: "K", estimated_granules: 80)

    patch confirm_scan_session_url(session), params: { only_new: 1 }

    assert_equal [ 80, 80 ], remedies(:nux_vomica).reload.values_at(:remaining_granules, :total_granules)
    assert_equal 65, remedies(:belladonna).reload.remaining_granules
  end

  test "plain confirm also adds granules to remedies already in inventory" do
    session = scan_with_known_and_new_items

    patch confirm_scan_session_url(session)

    assert_equal 65 + 80, remedies(:belladonna).reload.remaining_granules
    assert_equal I18n.t("flash.scan_sessions.confirmed", added: 2), flash[:notice]
  end

  test "show offers only-new and add-all when part of the tray is already in inventory" do
    get scan_session_url(scan_with_known_and_new_items)
    assert_response :success

    assert_select "span", text: I18n.t("scan_sessions.show.known_badge"), count: 1
    assert_select "form input[name=only_new][value='1']", count: 1
    assert_select "button", text: "Add only the new ones (1)"
    assert_select "button", text: "Add all (2)"
  end

  test "show offers no only-new button when every item is already in inventory" do
    session = scan_with_known_and_new_items
    session.scan_items.where(remedy_name: "Pulsatilla").destroy_all

    get scan_session_url(session)
    assert_select "input[name=only_new]", count: 0
    assert_select "button", text: "Add all (1)"
  end

  test "show offers a single confirm button when nothing is in inventory yet" do
    get scan_session_url(scan_sessions(:pending_scan))
    assert_select "form[action=?]", confirm_scan_session_path(scan_sessions(:pending_scan)), count: 1
    assert_select "input[name=only_new]", count: 0
  end

  test "show marks unclear tubes with their note and an empty scale, and counts only the clear ones" do
    session = scan_with_known_and_new_items
    unclear = session.scan_items.create!(remedy_name: "Sulphur", potency: "30", unclear: true, note: "cap <blue>, scale worn off")

    get scan_session_url(session)

    assert_select "span", text: I18n.t("scan_sessions.show.unclear_badge"), count: 1
    assert_select "#scan_item_#{unclear.id}" do
      assert_select "p", text: "cap <blue>, scale worn off"
      assert_select "select[name=scale] option[selected]", count: 1
      assert_select "select[name=scale] option[selected][value='']"
      assert_select "button", text: I18n.t("scan_sessions.show.mark_clear"), count: 0
    end
    assert_select "p", text: I18n.t("scan_sessions.show.unclear_notice", count: 1)
    assert_select "button", text: "Add only the new ones (1)"
    assert_select "button", text: "Add all (2)"
  end

  test "show does not say confirm all when an unclear tube would stay out" do
    session = scan_sessions(:pending_scan)
    session.scan_items.create!(remedy_name: "Sulphur", unclear: true)

    get scan_session_url(session)
    assert_select "button", text: I18n.t("scan_sessions.show.confirm_all"), count: 0
    assert_select "button", text: "Add all (2)"
  end

  test "show offers to accept a complete tube whose reading is in doubt" do
    session = scan_sessions(:pending_scan)
    doubtful = session.scan_items.create!(remedy_name: "Vomica", potency: "30", scale: "CH", unclear: true)

    get scan_session_url(session)
    assert_select "#scan_item_#{doubtful.id} button", text: I18n.t("scan_sessions.show.mark_clear"), count: 1
  end

  test "a scan with only unclear tubes can be closed, adds nothing and says so" do
    session = scan_sessions(:pending_scan)
    session.scan_items.destroy_all
    2.times { session.scan_items.create!(remedy_name: "?", unclear: true) }

    get scan_session_url(session)
    assert_select "main button", text: /Add|Confirm/, count: 0
    assert_select "button", text: I18n.t("scan_sessions.show.close_unclear"), count: 1

    assert_no_difference -> { families(:rossi).remedies.sum(:remaining_granules) } do
      patch confirm_scan_session_url(session)
    end
    assert session.reload.confirmed?
    assert_match(/0 remedies added.*2 unclear tubes were not added/, flash[:notice])
  end

  test "a confirmed scan says how many tubes were read and how many were left out" do
    session = scan_sessions(:pending_scan)
    session.scan_items.create!(remedy_name: "Sulphur", unclear: true)

    patch confirm_scan_session_url(session)
    get scan_session_url(session)

    assert_select "p", text: I18n.t("scan_sessions.show.confirmed_summary", count: 2)
    assert_select "p", text: I18n.t("scan_sessions.show.confirmed_unclear", count: 1)
  end

  test "show puts the tubes to check first and keeps the numbers used on Telegram" do
    clear, low_confidence = scan_items(:item_one), scan_items(:item_low_conf)
    items = [ clear, low_confidence, unclear_tube(scan_sessions(:pending_scan)) ].sort_by(&:id)

    get scan_session_url(scan_sessions(:pending_scan))

    expected = (items - [ clear ]) + [ clear ]
    assert_equal expected.map { |item| "scan_item_#{item.id}" }, css_select("tr[id^=scan_item_]").map { |row| row["id"] }
    items.each.with_index(1) do |item, number|
      assert_select "#number_scan_item_#{item.id}", text: number.to_s
      assert_select "#scan_item_#{item.id} [data-inline-edit-target=field]", count: 6
    end
  end

  test "show mentions corrections by number only for a scan sent through Telegram" do
    session = scan_sessions(:pending_scan)
    { web: 0, api: 0, telegram: 1 }.each do |source, count|
      session.update!(source: source)
      get scan_session_url(session)
      assert_select "p", { text: I18n.t("scan_sessions.show.telegram_numbers"), count: count }, source.to_s
    end
  end

  test "the photo on the review page opens larger" do
    session = scan_sessions(:pending_scan)
    attach_photo(session)

    get scan_session_url(session)
    assert_select "a[target=_blank][href*='/rails/active_storage/'] img"
  end

  test "a photo too large to decode is never shown and can't be analyzed again" do
    session = failed_scan_with_photo
    session.image.blob.update!(metadata: { too_large: true })

    get scan_session_url(session)
    assert_match I18n.t("scan_sessions.show.failed_too_large"), response.body
    assert_select "form[action=?]", retry_scan_session_path(session), count: 0
    assert_no_enqueued_jobs(only: ProcessScanJob) { patch retry_scan_session_url(session) }

    session.update!(status: :pending_review)
    [ scan_session_url(session), scan_sessions_url ].each do |url|
      get url
      assert_response :success
      assert_select "main img", count: 0
    end
  end

  test "the new scan page lets the person choose between camera and gallery" do
    get new_scan_session_url
    assert_select "input[type=file][accept='image/*']:not([capture])"
  end

  test "a confirmed scan lists only its unclear tubes, each with a form" do
    session = scan_sessions(:pending_scan)
    unclear = unclear_tube(session, note: "green <cap>", potency: "30")
    session.confirm_and_merge!

    get scan_session_url(session)
    assert_select "form[action=?]", identify_scan_item_path(unclear), count: 1 do
      assert_select "input[name='scan_item[remedy_name]'][value=?]", "Vomica"
      assert_select "input[name='scan_item[potency]'][value=?]", "30"
      assert_select "select[name='scan_item[scale]'] option[selected]", count: 0
      assert_select "input[name='scan_item[brand]']"
    end
    assert_select "#scan_item_#{unclear.id} p", text: "green <cap>"
    assert_select "form[action=?] input[name=_method][value=delete]", scan_item_path(unclear)
    assert_select "#scan_item_#{scan_items(:item_one).id}", count: 0
  end

  test "a scan whose author deleted their account can be reviewed and confirmed by the family" do
    session = scan_with_known_and_new_items
    session.update_column(:user_id, nil)

    [ scan_sessions_url, scan_session_url(session) ].each do |url|
      get url
      assert_response :success
    end
    patch confirm_scan_session_url(session)

    assert session.reload.confirmed?
    assert_equal 65 + 80, remedies(:belladonna).reload.remaining_granules
  end

  test "show renders an item without a confidence" do
    scan_items(:item_one).update_column(:confidence, nil)
    get scan_session_url(scan_sessions(:pending_scan))
    assert_response :success
    assert_select "#scan_item_#{scan_items(:item_one).id} span", text: "—"
  end

  test "show offers a retry for failed and empty scans that still have their photo" do
    failed = failed_scan_with_photo
    empty = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :pending_review)
    attach_photo(empty)

    [ failed, empty ].each do |session|
      get scan_session_url(session)
      assert_response :success
      assert_select "form[action=?]", retry_scan_session_path(session), count: 1
    end
  end

  test "show of a failed scan without a photo offers only a new upload" do
    session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :failed)
    get scan_session_url(session)
    assert_response :success
    assert_match(/went wrong/i, response.body)
    assert_select "main a[href=?]", new_scan_session_path
    assert_select "form[action=?]", retry_scan_session_path(session), count: 0
    refute_match(/animate-spin/, response.body) # poller must stop on the failed page
  end

  test "tenant isolation: cannot view another family's scan session" do
    get scan_session_url(scan_sessions(:bianchi_scan))
    assert_response :not_found
  end

  test "tenant isolation: cannot confirm another family's scan session" do
    foreign = scan_sessions(:bianchi_scan)
    patch confirm_scan_session_url(foreign)
    assert_response :not_found
    assert_equal "pending_review", foreign.reload.status
    # No Arnica leaked into rossi inventory.
    assert_nil families(:rossi).remedies.find_by("name LIKE ?", "%Arnica%")
  end

  test "tenant isolation: cannot cancel another family's scan session" do
    patch cancel_scan_session_url(scan_sessions(:bianchi_scan))
    assert_response :not_found
  end

  test "6th scan upload within a minute is rate limited and does not create a session or enqueue a job" do
    5.times do
      post scan_sessions_url
      assert_response :redirect
    end

    assert_no_difference "ScanSession.count" do
      assert_no_enqueued_jobs only: ProcessScanJob do
        post scan_sessions_url
      end
    end

    assert_redirected_to new_scan_session_path
    follow_redirect!
    assert_match I18n.t("flash.scan_sessions.rate_limited"), response.body
  end

  private

  def unclear_tube(session, **attributes)
    session.scan_items.create!(remedy_name: "Vomica", unclear: true, **attributes)
  end

  def attach_photo(session)
    session.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
  end

  def failed_scan_with_photo(family: families(:rossi), user: users(:marco))
    family.scan_sessions.create!(user: user, source: :web, status: :failed).tap { |session| attach_photo(session) }
  end

  # Belladonna 30CH is already in the rossi inventory, Pulsatilla 30CH is not.
  def scan_with_known_and_new_items
    session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :pending_review)
    %w[Belladonna Pulsatilla].each do |name|
      session.scan_items.create!(remedy_name: name, potency: "30", scale: "CH", brand: "Boiron", confidence: 0.9, estimated_granules: 80)
    end
    session
  end
end
