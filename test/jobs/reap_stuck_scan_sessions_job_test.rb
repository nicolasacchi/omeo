require "test_helper"

class ReapStuckScanSessionsJobTest < ActiveJob::TestCase
  setup do
    @sent = sent = []
    @original_send_message = TelegramNotifier.method(:send_message)
    TelegramNotifier.define_singleton_method(:send_message) { |**message| sent << message }
  end

  teardown do
    TelegramNotifier.define_singleton_method(:send_message, @original_send_message)
  end

  test "gives up only the scans that have waited too long for their photo" do
    stuck = scan(:processing, 11.minutes.ago)
    downloading = scan(:processing, 6.minutes.ago)
    pending_review = scan(:pending_review, 11.minutes.ago)

    ReapStuckScanSessionsJob.perform_now

    assert stuck.reload.failed?
    assert downloading.reload.processing?, "its download may still be retried"
    assert pending_review.reload.pending_review?
  end

  test "the sender of a lost photo is told once, in their language" do
    users(:sofia).update!(locale: "it")
    scan(:processing, 11.minutes.ago)

    2.times { ReapStuckScanSessionsJob.perform_now }

    assert_equal({ chat_id: "12345", text: I18n.t("telegram.photos.failed", locale: :it) }, @sent.sole)
  end

  test "one scan that raises does not abort the sweep" do
    first = scan(:processing, 30.minutes.ago)
    second = scan(:processing, 30.minutes.ago)
    attempts = 0
    TelegramNotifier.define_singleton_method(:send_message) { |**_message| raise "boom" if (attempts += 1) == 1 }

    ReapStuckScanSessionsJob.perform_now

    assert_equal 2, attempts
    assert first.reload.failed?
    assert second.reload.failed?
  end

  private

  def scan(status, updated_at)
    families(:rossi).scan_sessions.create!(user: users(:sofia), source: :telegram, status: status, updated_at: updated_at)
  end
end
