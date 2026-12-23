require "test_helper"

class ReapStuckScanSessionsJobTest < ActiveJob::TestCase
  test "reaps only processing sessions older than the stuck threshold" do
    old_processing = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :processing)
    old_processing.update_column(:updated_at, 21.minutes.ago)

    recent_processing = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :processing)
    recent_processing.update_column(:updated_at, 5.minutes.ago)

    old_pending_review = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :pending_review)
    old_pending_review.update_column(:updated_at, 21.minutes.ago)

    ReapStuckScanSessionsJob.new.perform

    assert old_processing.reload.failed?, "a stale processing session must be reaped"
    assert recent_processing.reload.processing?, "a fresh processing session must be left alone"
    assert old_pending_review.reload.pending_review?, "only :processing sessions are in scope, regardless of age"
  end

  test "a retried scan created days ago is not reaped" do
    session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :failed)
    session.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
    session.update_columns(created_at: 3.days.ago, updated_at: 3.days.ago)
    assert session.restart_processing!

    ReapStuckScanSessionsJob.new.perform

    assert session.reload.processing?
  end

  test "the sender of a stuck Telegram scan is told once that it failed" do
    user = users(:marco)
    user.update!(locale: "it")
    session = user.family.scan_sessions.create!(user: user, source: :telegram, status: :processing)
    session.image.attach(io: StringIO.new("fake-jpeg"), filename: "t.jpg", content_type: "image/jpeg")
    session.update_column(:updated_at, 21.minutes.ago)
    conversation = user.telegram_conversations.create!(
      chat_id: "555", flow: "scan_correction", scan_session_id: session.id,
      state: { "scan_session_id" => session.id, "messages" => [], "step" => "waiting" }, expires_at: 10.minutes.from_now
    )

    sent = capturing_telegram { 2.times { ReapStuckScanSessionsJob.new.perform } }

    assert session.reload.failed?
    assert_equal "555", sent.sole[:chat_id]
    assert_includes sent.sole[:text], I18n.t("telegram.scan_results.failed_retryable", locale: :it)
    refute TelegramConversation.exists?(conversation.id)
  end

  test "one record raising on reap does not abort the sweep" do
    bad = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :processing)
    bad.update_column(:updated_at, 30.minutes.ago)
    good = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :processing)
    good.update_column(:updated_at, 30.minutes.ago)

    with_update_raising_for(bad.id) do
      ReapStuckScanSessionsJob.new.perform
    end

    assert bad.reload.processing?, "the record whose update! raised is left untouched, not partially applied"
    assert good.reload.failed?, "the sweep must continue past the bad record and still reap the rest"
  end

  private

  def capturing_telegram
    sent = []
    original = TelegramNotifier.method(:send_message)
    TelegramNotifier.define_singleton_method(:send_message) { |**message| sent << message }
    yield
    sent
  ensure
    TelegramNotifier.define_singleton_method(:send_message, original)
  end

  # Monkeypatch ScanSession#update! to raise for one specific id, for the
  # duration of the block, restoring the original method afterward.
  def with_update_raising_for(bad_id)
    original_update = ScanSession.instance_method(:update!)
    ScanSession.define_method(:update!) do |*args, **kwargs|
      raise "simulated per-record failure" if id == bad_id
      original_update.bind(self).call(*args, **kwargs)
    end
    yield
  ensure
    ScanSession.define_method(:update!, original_update)
  end
end
