require "test_helper"

class ProcessScanJobTest < ActiveJob::TestCase
  setup do
    @session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :processing)
    @session.image.attach(io: StringIO.new("fake-jpeg-bytes"), filename: "tubes.jpg", content_type: "image/jpeg")
    @original_instance = Vision::Adapter.method(:instance)

    @sent = []
    TelegramNotifier.singleton_class.define_method(:_orig_send_message, TelegramNotifier.method(:send_message))
    TelegramNotifier.singleton_class.define_method(:send_message) do |**args|
      Thread.current[:_psj_sent] ||= []
      Thread.current[:_psj_sent] << args
    end
    Thread.current[:_psj_sent] = @sent
    TelegramNotifier.singleton_class.define_method(:_orig_chat_action, TelegramNotifier.method(:send_chat_action))
    TelegramNotifier.singleton_class.define_method(:send_chat_action) { |**_args| nil }
  end

  teardown do
    Vision::Adapter.singleton_class.define_method(:instance, @original_instance)
    TelegramNotifier.singleton_class.define_method(:send_message, TelegramNotifier.method(:_orig_send_message))
    TelegramNotifier.singleton_class.define_method(:send_chat_action, TelegramNotifier.method(:_orig_chat_action))
    Thread.current[:_psj_sent] = nil
  end

  # Override Vision::Adapter.instance to return a fake whose #analyze yields the
  # given canned results, for the duration of the block.
  def with_vision(results)
    fake = Object.new
    fake.define_singleton_method(:analyze) { |_b64| results }
    Vision::Adapter.define_singleton_method(:instance) { fake }
    yield
  end

  test "happy path builds normalized items, persists tube_type, and flips to pending_review" do
    with_vision([
      { remedy_name: "belladonna", potency: "30", scale: "CH", brand: "Boiron", tube_type: "globuli", confidence: 0.9 }
    ]) do
      ProcessScanJob.new.perform(@session.id)
    end

    @session.reload
    assert @session.pending_review?
    assert_equal 1, @session.scan_items.count
    item = @session.scan_items.first
    assert_equal "globuli", item.tube_type
    assert_match(/belladonna/i, item.remedy_name) # RemedyNormalizer canonicalizes
    assert item.estimated_granules.present?
  end

  test "atomic swap replaces stale items left by a prior attempt" do
    @session.scan_items.create!(remedy_name: "Stale", potency: "9", scale: "CH", confidence: 0.5)
    with_vision([
      { remedy_name: "Arnica Montana", potency: "9", scale: "CH", brand: "Boiron", tube_type: "granules", confidence: 0.9 }
    ]) do
      ProcessScanJob.new.perform(@session.id)
    end

    names = @session.reload.scan_items.pluck(:remedy_name)
    assert_equal 1, names.length
    refute_includes names, "Stale"
  end

  test "marks the session failed when no image and no telegram file id" do
    session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :processing)
    ProcessScanJob.new.perform(session.id)
    assert session.reload.failed?
  end

  test "empty vision result leaves the session in pending_review with zero items" do
    with_vision([]) { ProcessScanJob.new.perform(@session.id) }
    @session.reload
    assert @session.pending_review?
    assert_equal 0, @session.scan_items.count
  end

  test "telegram scan posts formatted, HTML-escaped results and moves conversation to review" do
    session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :telegram, status: :processing)
    session.image.attach(io: StringIO.new("fake-jpeg-bytes"), filename: "t.jpg", content_type: "image/jpeg")
    conversation = users(:marco).telegram_conversations.create!(
      chat_id: "555", flow: "scan_correction", scan_session_id: session.id,
      state: { "scan_session_id" => session.id, "messages" => [], "step" => "waiting" },
      expires_at: 30.minutes.from_now
    )

    with_vision([
      { remedy_name: "Calc & <Phos>", potency: "30", scale: "CH", brand: "Boiron", tube_type: "granules", confidence: 0.9 }
    ]) do
      ProcessScanJob.new.perform(session.id)
    end

    assert session.reload.pending_review?
    msg = @sent.find { |m| m[:text].to_s.include?("Found") }
    assert msg, "expected a results message to be sent"
    # The < > & in the OCR'd name are escaped for Telegram HTML mode (casing may
    # be normalized by RemedyNormalizer, so assert on the entities, not the word).
    assert_includes msg[:text], "&amp;"
    assert_includes msg[:text], "&lt;"
    assert_includes msg[:text], "&gt;"
    refute_includes msg[:text], "Calc & <"
    assert_equal "review", conversation.reload.state_data["step"]
  end

  test "a non-processing session is left untouched (idempotency guard)" do
    @session.update!(status: :confirmed)
    with_vision([ { remedy_name: "X", potency: "30", scale: "CH", confidence: 0.9 } ]) do
      ProcessScanJob.new.perform(@session.id)
    end
    assert @session.reload.confirmed?
    assert_equal 0, @session.scan_items.count
  end

  test "a transient vision error propagates and leaves the session processing for retry" do
    with_vision_raising(Vision::TransientError) do
      assert_raises(Vision::TransientError) { ProcessScanJob.new.perform(@session.id) }
    end
    assert @session.reload.processing?, "must stay processing so retry_on can re-run (not demoted to failed)"
  end

  test "a non-retryable vision error marks the session failed" do
    with_vision_raising(Vision::ApiError) do
      assert_raises(Vision::ApiError) { ProcessScanJob.new.perform(@session.id) }
    end
    assert @session.reload.failed?
  end

  private

  # Override Vision::Adapter.instance to return a fake whose #analyze raises.
  def with_vision_raising(error_class)
    fake = Object.new
    fake.define_singleton_method(:analyze) { |_b64| raise error_class }
    Vision::Adapter.define_singleton_method(:instance) { fake }
    yield
  end
end
