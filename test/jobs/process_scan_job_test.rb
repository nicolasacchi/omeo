require "test_helper"

class ProcessScanJobTest < ActiveJob::TestCase
  # A minimal but real, decodable JPEG. ProcessScanJob's Vips-based
  # preprocessing no longer has a silent "ship the undecoded original"
  # fallback (see the preprocessing-failure test below), so fixtures need
  # actual image bytes rather than an arbitrary placeholder string.
  #
  # Computed lazily (NOT as an eager class-body constant): libvips is not
  # fork-safe once initialized. Parallel testing forks workers from a parent
  # that has already loaded every test file; touching Vips at load time would
  # initialize libvips in the parent, and the forked children then deadlock on
  # the inherited-but-dead threadpool the first time they call into libvips.
  # Memoizing per-process defers the first Vips call into each forked worker.
  def self.tiny_jpeg_bytes
    @tiny_jpeg_bytes ||= Vips::Image.black(4, 4).jpegsave_buffer(Q: 80)
  end

  setup do
    @session = families(:rossi).scan_sessions.create!(user: users(:marco), source: :web, status: :processing)
    @session.image.attach(io: StringIO.new(self.class.tiny_jpeg_bytes), filename: "tubes.jpg", content_type: "image/jpeg")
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
    session, conversation = telegram_scan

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
    assert_equal Telegram::Keyboards.scan_review(session, locale: "en"), msg[:reply_markup]
  end

  test "an Italian user gets the results in Italian, with the number already in inventory" do
    users(:marco).update!(locale: "it")
    session, = telegram_scan

    with_vision([
      { remedy_name: "Belladonna", potency: "30", scale: "CH", brand: "Boiron", tube_type: "granules", confidence: 0.9 },
      { remedy_name: "Pulsatilla", potency: "30", scale: "CH", brand: "Boiron", tube_type: "granules", confidence: 0.9 }
    ]) do
      ProcessScanJob.new.perform(session.id)
    end

    msg = @sent.sole
    assert_includes msg[:text], "Ho trovato 2 rimedi"
    assert_includes msg[:text], "1 è già in inventario"
    assert_equal Telegram::Keyboards.scan_review(session.reload, locale: "it"), msg[:reply_markup]
  end

  test "unclear tubes are listed after the clear ones, under their own number and with an escaped note" do
    session, = telegram_scan

    with_vision([
      { remedy_name: "Pulsatilla", potency: "30", scale: "CH", tube_type: "granules", confidence: 0.9, unclear: false, note: nil },
      { remedy_name: "?", potency: nil, scale: "CH", brand: "Boiron", tube_type: "granules", confidence: 0.4, unclear: true, note: "cap <blue> & worn" },
      { remedy_name: "Sulphur", potency: "9", scale: "CH", tube_type: "granules", confidence: 0.9, unclear: false, note: nil }
    ]) { ProcessScanJob.new.perform(session.id) }

    text = @sent.sole[:text]
    assert_includes text, "Found 2 remedies"
    assert_includes text, "1 tube is unclear and won't be added"
    assert_equal [ 1, 3, 2 ], text.lines.grep(/\A\d+\. /).map(&:to_i)
    assert_includes text, "2. ? ? CH (Boiron) — cap &lt;blue&gt; &amp; worn"
    assert_includes text, "number 2 is 30 CH"
    assert_includes button_texts(@sent.sole).join, "Add all (2)"
  end

  test "when every tube is unclear nothing promises to add tubes" do
    session, = telegram_scan
    with_vision([
      { remedy_name: "Sulphur", potency: "30", scale: nil, tube_type: "granules", confidence: 0.4, unclear: true, note: nil }
    ]) { ProcessScanJob.new.perform(session.id) }

    message = @sent.sole
    refute_match(/Found/, message[:text])
    assert_includes message[:text], "1. Sulphur 30 ?"
    assert_equal [ "✅ Close without adding anything", "❌ Discard" ], button_texts(message)
  end

  test "an Italian user gets the empty and failed texts in Italian" do
    users(:marco).update!(locale: "it")

    empty, = telegram_scan
    with_vision([]) { ProcessScanJob.new.perform(empty.id) }

    failed, = telegram_scan
    with_vision_raising(Vision::ApiError) do
      assert_raises(Vision::ApiError) { ProcessScanJob.new.perform(failed.id) }
    end

    assert_equal [
      I18n.t("telegram.scan_results.empty", locale: :it),
      I18n.t("telegram.scan_results.failed_retryable", locale: :it)
    ], @sent.map { |m| m[:text] }
  end

  test "a failed scan without a stored photo asks to send it again" do
    session, = telegram_scan(photo: false)
    ProcessScanJob.new.perform(session.id)
    assert_equal I18n.t("telegram.scan_results.failed", locale: :en), @sent.sole[:text]
  end

  test "a full tray is split into messages Telegram accepts, with the keyboard only on the last" do
    session, = telegram_scan
    results = Array.new(100) do |i|
      { remedy_name: "Testscan & Remedy #{i}", potency: "30", scale: "CH", brand: "Brand <#{"x" * 60}>", tube_type: "granules", confidence: 0.9 }
    end
    with_vision(results) { ProcessScanJob.new.perform(session.id) }

    assert_operator @sent.size, :>, 1
    assert @sent.all? { |m| m[:text].length < 4000 }
    *leading, last = @sent
    assert leading.none? { |m| m[:reply_markup] }
    assert last[:reply_markup]

    item_lines = @sent.flat_map { |m| m[:text].lines(chomp: true) }.grep(/\A\d+\. /)
    assert_equal (1..100).to_a, item_lines.map(&:to_i)
    assert item_lines.all? { |line| line.end_with?("✅") }, "no line may be cut"
  end

  test "a scan cancelled during the vision call is not reopened" do
    session, = telegram_scan
    fake = Object.new
    fake.define_singleton_method(:analyze) do |_b64|
      ScanSession.find(session.id).cancelled!
      [ { remedy_name: "Pulsatilla", potency: "30", scale: "CH", confidence: 0.9 } ]
    end
    Vision::Adapter.define_singleton_method(:instance) { fake }

    ProcessScanJob.new.perform(session.id)

    assert session.reload.cancelled?
    assert_empty session.scan_items
    assert_empty @sent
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

  test "an image preprocessing failure marks the session failed instead of shipping the undecoded original" do
    with_thumbnail_buffer_raising(Vips::Error.new("corrupt image")) do
      assert_raises(Vips::Error) { ProcessScanJob.new.perform(@session.id) }
    end
    assert @session.reload.failed?
    # No vision call should have happened -- preprocessing failed first.
    assert_equal 0, @session.scan_items.count
  end

  test "a photo too large to decode fails without decoding it and tells the sender" do
    session, = telegram_scan(photo: false)
    huge = Vips::Image.black(15_000, 15_000).jpegsave_buffer(Q: 20)
    session.image.attach(io: StringIO.new(huge), filename: "t.jpg", content_type: "image/jpeg")

    with_thumbnail_buffer_raising(RuntimeError.new("the photo was decoded")) do
      ProcessScanJob.perform_now(session.id)
    end

    assert session.reload.failed?
    refute session.retryable?
    assert_includes @sent.sole[:text], I18n.t("telegram.scan_results.failed_too_large", locale: :en)
  end

  private

  def button_texts(message)
    message[:reply_markup][:inline_keyboard].flatten.pluck(:text)
  end

  def telegram_scan(photo: true)
    user = users(:marco)
    session = user.family.scan_sessions.create!(user: user, source: :telegram, status: :processing)
    session.image.attach(io: StringIO.new(self.class.tiny_jpeg_bytes), filename: "t.jpg", content_type: "image/jpeg") if photo
    conversation = user.telegram_conversations.create!(
      chat_id: "555", flow: "scan_correction", scan_session_id: session.id,
      state: { "scan_session_id" => session.id, "messages" => [], "step" => "waiting" },
      expires_at: 30.minutes.from_now
    )
    [ session, conversation ]
  end

  # Stub Vips::Image.thumbnail_buffer (dispatched dynamically via
  # method_missing, so there's no pre-existing singleton method to save/
  # restore) to raise, for the duration of the block.
  def with_thumbnail_buffer_raising(error)
    Vips::Image.define_singleton_method(:thumbnail_buffer) { |*_args, **_opts| raise error }
    yield
  ensure
    Vips::Image.singleton_class.send(:remove_method, :thumbnail_buffer)
  end

  # Override Vision::Adapter.instance to return a fake whose #analyze raises.
  def with_vision_raising(error_class)
    fake = Object.new
    fake.define_singleton_method(:analyze) { |_b64| raise error_class }
    Vision::Adapter.define_singleton_method(:instance) { fake }
    yield
  end
end
