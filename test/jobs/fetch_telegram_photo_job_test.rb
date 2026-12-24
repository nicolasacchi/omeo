require "test_helper"

class FetchTelegramPhotoJobTest < ActiveJob::TestCase
  TOKEN = "123456:secret-token"

  # Lazily, never in a constant: libvips must not start before the test workers fork.
  def self.photo
    @photo ||= Vips::Image.black(4, 4).jpegsave_buffer(Q: 80)
  end

  setup do
    @telegram = telegram = Faraday::Adapter::Test::Stubs.new
    api = TelegramNotifier::Api.new(TOKEN)
    connection = Faraday.new(url: api.url) do |f|
      f.request :url_encoded
      f.adapter :test, telegram
    end
    api.define_singleton_method(:connection) { connection }
    @original_api = TelegramNotifier.instance_variable_get(:@api)
    TelegramNotifier.instance_variable_set(:@api, api)

    @sent = sent = []
    @original_send_message = TelegramNotifier.method(:send_message)
    TelegramNotifier.define_singleton_method(:send_message) { |**message| sent << message }

    @original_domain = ENV["APP_DOMAIN"]
    ENV["APP_DOMAIN"] = "remedium.example"

    @sofia = users(:sofia)
    @scan = waiting_scan
  end

  teardown do
    TelegramNotifier.instance_variable_set(:@api, @original_api)
    TelegramNotifier.define_singleton_method(:send_message, @original_send_message)
    ENV["APP_DOMAIN"] = @original_domain
  end

  test "stores the photo for review and tells the sender what to say to the agent" do
    serve_photo
    FetchTelegramPhotoJob.perform_now(@scan.id, "photo-1")

    assert @scan.reload.pending_review?
    assert_equal self.class.photo, @scan.image.download
    assert_equal "image/jpeg", @scan.image.content_type
    message = @sent.sole
    assert_equal "12345", message[:chat_id]
    assert_includes message[:text], "saved as scan #{@scan.id}"
    assert_includes message[:text], "\"read photo #{@scan.id} in Remedium\""
    assert_equal "https://remedium.example/scans/#{@scan.id}", message[:text].lines.last
  end

  test "the message is in the sender's language, without a link when the app's address is unknown" do
    ENV["APP_DOMAIN"] = nil
    @sofia.update!(locale: "it")
    serve_photo
    FetchTelegramPhotoJob.perform_now(@scan.id, "photo-1")

    assert_includes @sent.sole[:text], "«leggi la foto #{@scan.id} di Remedium»"
    assert_no_match(/http/, @sent.sole[:text])
  end

  test "each photo of an album gets one message that names its own scan" do
    scans = [ @scan, waiting_scan, waiting_scan ]
    serve_photo
    scans.each { |scan| FetchTelegramPhotoJob.perform_now(scan.id, "photo-#{scan.id}") }

    assert scans.all? { |scan| scan.reload.pending_review? && scan.image.attached? }
    assert_equal scans.map(&:id), @sent.map { |message| message[:text][/saved as scan (\d+)/, 1].to_i }
  end

  test "a scan cancelled during the download stays cancelled, without photo and message" do
    serve_photo { ScanSession.find(@scan.id).cancelled! }

    assert_no_difference -> { ActiveStorage::Blob.count } do
      FetchTelegramPhotoJob.perform_now(@scan.id, "photo-1")
    end

    assert @scan.reload.cancelled?
    assert_not @scan.image.attached?
    assert_empty @sent
  end

  test "a download that works at the second attempt is stored, with one message" do
    downloads = 0
    serve_photo { raise Faraday::ConnectionFailed, "down" if (downloads += 1) == 1 }
    fetch_with_retries

    assert_equal 2, downloads
    assert @scan.reload.pending_review?
    assert_match(/saved as scan/, @sent.sole[:text])
  end

  test "after three failed attempts the scan has failed and the sender is asked once to send the photo again" do
    downloads = 0
    serve_photo do
      downloads += 1
      raise Faraday::TimeoutError
    end
    fetch_with_retries

    assert_equal 3, downloads
    assert @scan.reload.failed?
    assert_not @scan.image.attached?
    assert_equal "12345", @sent.sole[:chat_id]
    assert_equal I18n.t("telegram.photos.failed", locale: :en), @sent.sole[:text]
  end

  test "a scan cancelled between the attempts gets no failure message" do
    serve_photo do
      ScanSession.where(id: @scan.id).update_all(status: :cancelled)
      raise Faraday::TimeoutError
    end
    fetch_with_retries

    assert @scan.reload.cancelled?
    assert_empty @sent
  end

  test "an error page instead of the photo is a failure that never logs the bot token" do
    serve_photo(status: 502, body: "<h1>Bad Gateway</h1>")
    log = capture_log { fetch_with_retries }

    assert @scan.reload.failed?
    assert_match(/gave up on scan #{@scan.id}.*502/, log)
    assert_no_match(/secret-token/, log)
  end

  test "a photo too large to decode fails at once, with its own sentence" do
    serve_photo(body: Vips::Image.black(15_000, 15_000).jpegsave_buffer(Q: 20))
    assert_no_enqueued_jobs { FetchTelegramPhotoJob.perform_now(@scan.id, "photo-1") }

    assert @scan.reload.failed?
    assert_not @scan.image.attached?
    assert_equal I18n.t("telegram.photos.too_large", locale: :en), @sent.sole[:text]
  end

  test "a file over the size limit is not downloaded" do
    downloads = 0
    serve_photo(file_size: 15.megabytes + 1) { downloads += 1 }
    FetchTelegramPhotoJob.perform_now(@scan.id, "photo-1")

    assert_equal 0, downloads
    assert @scan.reload.failed?
    assert_equal I18n.t("telegram.photos.too_large", locale: :en), @sent.sole[:text]
  end

  test "a file that is not a photo fails at once" do
    serve_photo(body: "<svg xmlns='http://www.w3.org/2000/svg'/>")
    assert_no_enqueued_jobs { FetchTelegramPhotoJob.perform_now(@scan.id, "photo-1") }

    assert @scan.reload.failed?
    assert_equal I18n.t("telegram.photos.failed", locale: :en), @sent.sole[:text]
  end

  test "the photo of someone who unlinked Telegram meanwhile is stored without a message" do
    @sofia.unlink_telegram!
    serve_photo
    FetchTelegramPhotoJob.perform_now(@scan.id, "photo-1")

    assert @scan.reload.pending_review?
    assert_empty @sent
  end

  private

  def waiting_scan
    families(:rossi).scan_sessions.create!(user: @sofia, source: :telegram, status: :processing)
  end

  # Telegram's two answers: where the file is, then the file. The block runs
  # during the download.
  def serve_photo(body: self.class.photo, status: 200, file_size: body.bytesize, &during_download)
    file = { file_id: "f", file_unique_id: "u", file_size: file_size, file_path: "photos/file_1.jpg" }
    @telegram.post("/bot#{TOKEN}/getFile") { [ 200, {}, { ok: true, result: file }.to_json ] }
    @telegram.get("/file/bot#{TOKEN}/photos/file_1.jpg") do
      during_download&.call
      [ status, {}, body ]
    end
  end

  def fetch_with_retries
    perform_enqueued_jobs(only: FetchTelegramPhotoJob) { FetchTelegramPhotoJob.perform_later(@scan.id, "photo-1") }
  end

  def capture_log
    io = StringIO.new
    loggers = [ Rails.logger, ActiveJob::Base.logger ]
    Rails.logger = ActiveJob::Base.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger, ActiveJob::Base.logger = loggers
  end
end
