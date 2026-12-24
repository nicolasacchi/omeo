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

  test "index tells a photo to read from a scan to review" do
    unread = unread_photo
    get scan_sessions_url
    assert_select "a[href=?] span", scan_session_path(unread), text: "To read"
    assert_select "a[href=?] span", scan_session_path(scan_sessions(:pending_scan)), text: "To review"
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

  test "show says before the buttons how a confirm changes the stock of the known remedies" do
    session = scan_with_known_and_new_items
    session.scan_items.create!(remedy_name: "Belladonna", potency: "30", scale: "CH", estimated_granules: 40)

    get scan_session_url(session)
    assert_select "#stock_changes li", count: 1 do
      assert_select "span", text: "Belladonna 30CH × 2"
      assert_select "span", text: "65 → 185"
    end
    assert_operator response.body.index("stock_changes"), :<, response.body.index("Add all (3)")

    patch confirm_scan_session_url(session)
    assert_equal 185, remedies(:belladonna).reload.remaining_granules
  end

  test "show of only new remedies says so instead of listing stock" do
    get scan_session_url(scan_sessions(:pending_scan))
    assert_select "#stock_changes", count: 0
    assert_select "#review_actions p", text: I18n.t("scan_sessions.review_actions.all_new", count: 2)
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

  test "show puts the tubes to check first" do
    clear, low_confidence = scan_items(:item_one), scan_items(:item_low_conf)
    items = [ clear, low_confidence, unclear_tube(scan_sessions(:pending_scan)) ].sort_by(&:id)

    get scan_session_url(scan_sessions(:pending_scan))

    expected = (items - [ clear ]) + [ clear ]
    assert_equal expected.map { |item| "scan_item_#{item.id}" }, css_select("tr[id^=scan_item_]").map { |row| row["id"] }
    items.each do |item|
      assert_select "#scan_item_#{item.id} [data-inline-edit-target=field]", count: 6
    end
  end

  test "the photo on the review page opens larger" do
    session = scan_sessions(:pending_scan)
    attach_photo(session)

    get scan_session_url(session)
    assert_select "a[target=_blank][href*='/rails/active_storage/'] img"
  end

  test "a photo too large to decode is never shown" do
    session = unread_photo
    session.image.blob.update!(metadata: { too_large: true })

    [ scan_session_url(session), scan_sessions_url ].each do |url|
      get url
      assert_response :success
      assert_select "main img", count: 0
    end
  end

  test "an uploaded photo waits to be read at once, without a job of ours" do
    assert_no_enqueued_jobs(except: ActiveStorage::AnalyzeJob) do
      assert_difference(-> { families(:rossi).scan_sessions.to_read.count }, 1) { upload jpeg }
    end

    scan = families(:rossi).scan_sessions.order(:id).last
    assert_redirected_to scan_session_path(scan)
    assert_equal [ "web", users(:marco), nil ], [ scan.source, scan.user, scan.via ]
    follow_redirect!
    assert_select "main img[alt=?]", I18n.t("scan_sessions.show.photo_alt")
    assert_select "p", text: "Read photo #{scan.id} in Remedium"
    assert_select "main a[href=?]", new_remedy_path
    assert_select "form[action=?]", cancel_scan_session_path(scan)
    assert_select "form[action=?]", confirm_scan_session_path(scan), count: 0
  end

  test "the phrase for the agent follows the person's language" do
    users(:marco).update!(locale: "it")
    scan = unread_photo
    get scan_session_url(scan)
    assert_select "p", text: "Leggi la foto #{scan.id} di Remedium"
  end

  test "the form says why a photo is refused" do
    users(:marco).update!(locale: "it")
    huge = Vips::Image.black(15_000, 15_000).jpegsave_buffer(Q: 20)

    { "<html>not a photo</html>" => /JPEG, PNG, WEBP o HEIC/, huge => /troppi pixel/, nil => /La foto manca/ }.each do |bytes, reason|
      assert_no_difference("ScanSession.count") { upload bytes }
      assert_response :unprocessable_entity
      assert_select "#image_error", text: reason
      assert_select "input[type=file][aria-describedby=image_error]"
    end

    post scan_sessions_url, params: { image: "tray.jpg" }
    assert_response :unprocessable_entity
  end

  test "an album of photos goes through, a flood of them does not" do
    limit = ScanSessionsController::SCAN_RATE_LIMIT_PER_MINUTE
    Rails.cache.write("web_scan_rate:#{users(:marco).id}", limit - 1, raw: true)

    assert_difference("ScanSession.count", 1) { 2.times { upload jpeg } }
    assert_redirected_to new_scan_session_path
    assert_equal I18n.t("flash.scan_sessions.rate_limited"), flash[:alert]
  end

  test "a photo on its way from Telegram keeps the page polling until it is there" do
    scan = families(:rossi).scan_sessions.create!(user: users(:marco), source: :telegram, status: :processing)
    get scan_session_url(scan)
    # What poll_controller.js looks for.
    assert_select "[data-controller=poll] .animate-spin"

    scan.update!(status: :pending_review)
    attach_photo(scan)
    get scan_session_url(scan)
    refute_match(/animate-spin/, response.body)

    scan.update!(status: :failed)
    get scan_session_url(scan)
    refute_match(/animate-spin/, response.body)
  end

  test "a photo that never arrived can be uploaded instead" do
    scan = families(:rossi).scan_sessions.create!(user: users(:marco), source: :telegram, status: :failed)
    get scan_session_url(scan)
    assert_select "main p", text: I18n.t("scan_sessions.show.failed_title")
    assert_select "main a[href=?]", new_scan_session_path
  end

  test "a scan with neither photo nor tubes can only be discarded" do
    scan = families(:rossi).scan_sessions.create!(user: users(:marco), source: :api, status: :pending_review)
    get scan_session_url(scan)
    assert_select "#scan_review p", text: I18n.t("scan_sessions.empty_review.empty")

    patch cancel_scan_session_url(scan)
    assert scan.reload.cancelled?
  end

  test "a confirmed scan can't be discarded any more" do
    scan = scan_sessions(:pending_scan)
    scan.confirm_and_merge!(user: users(:marco))

    patch cancel_scan_session_url(scan)
    assert_redirected_to scan_session_path(scan)
    assert scan.reload.confirmed?
  end

  test "the new scan page lets the person choose between camera and gallery" do
    get new_scan_session_url
    assert_select "input[type=file][accept='image/*']:not([capture])"
  end

  test "a confirmed scan lists only its unclear tubes, each with a form" do
    session = scan_sessions(:pending_scan)
    unclear = unclear_tube(session, note: "green <cap>", potency: "30")
    session.confirm_and_merge!(user: users(:marco))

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
    assert_select "#scan_item_#{scan_items(:item_one).id}:not(.bg-amber-50)"
    assert_select "#scan_item_#{scan_items(:item_one).id} span", text: /%|Conf/, count: 0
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

  private

  def unclear_tube(session, **attributes)
    session.scan_items.create!(remedy_name: "Vomica", unclear: true, **attributes)
  end

  def attach_photo(session)
    session.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
  end

  def unread_photo
    families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :pending_review)
      .tap { |session| attach_photo(session) }
  end

  # Lazy: libvips must not start before the parallel workers fork.
  def jpeg = @jpeg ||= Vips::Image.black(40, 20).jpegsave_buffer

  def upload(bytes)
    photo = Rack::Test::UploadedFile.new(StringIO.new(bytes), "image/jpeg", original_filename: "tray.jpg") if bytes
    post scan_sessions_url, params: { image: photo }.compact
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
