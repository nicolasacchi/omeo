require "test_helper"

class ScanSessionsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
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

  test "show renders an error state with a retry link for a failed scan" do
    session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :failed)
    get scan_session_url(session)
    assert_response :success
    assert_match(/went wrong/i, response.body)
    assert_match(/Try again/i, response.body)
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
end
