# On-demand LLM eval harness (see doc/eval-harness.md).
#
# `rake eval:router` and `rake eval:vision` hit REAL provider APIs and are
# intentionally NOT run in CI — they exist to make the next prompt/provider
# change measurable (pass rate, precision/recall, latency) instead of the
# hand-run benchmarks in doc/prompt-testing-results.md. Both degrade
# gracefully (print a message, exit 0) when a required API key or fixture is
# absent, so they never break a keyless environment. LLM_PROVIDERS=<name>
# restricts a run to a single provider.
#
# This file (lib/tasks/*) is excluded from Zeitwerk autoloading
# (config.autoload_lib(ignore: %w[assets tasks])), so EvalHarness is a plain
# top-level module defined here rather than an app/ autoloaded constant.
module EvalHarness
  NO_PROVIDER = "skipped: set OPENROUTER_API_KEY or LUMO_API_KEY (and check LLM_PROVIDERS) to run against a live provider."

  def self.provider_configured?
    Llm::Provider.chain.any?
  end

  # AiRouter#build_messages walks conversation.state_data and (via
  # context_flags_line -> pending_scan?) @user.telegram_conversations, so the
  # eval needs REAL ActiveRecord User/Family/TelegramConversation records, not
  # stand-in structs. eval:router wraps every case in a transaction that is
  # always rolled back (see the task body) so none of this ever persists.
  module Router
    module_function

    # Fuzzy subset match: every expected key must be present on the live
    # action's params with a "close enough" value. Deliberately loose (case-
    # insensitive substring for strings, membership for arrays, stringified
    # equality otherwise) because this compares non-deterministic LLM output
    # against a hand-transcribed golden set — brittle exact-match would make
    # the harness flaky rather than useful as a signal. Scan corrections are
    # the exception, see corrections_match?.
    def subset_match?(expected, actual)
      return true if expected.blank?
      return false unless actual.is_a?(Hash)

      expected.all? do |key, expected_value|
        next false unless actual.key?(key)
        actual_value = actual[key]
        next corrections_match?(expected_value, actual_value) if key == "corrections"

        case expected_value
        when String
          a = actual_value.to_s.downcase.strip
          e = expected_value.downcase.strip
          a.include?(e) || e.include?(a)
        when Array
          actual_list = Array(actual_value).map { |v| v.to_s.downcase }
          expected_value.all? { |ev| actual_list.any? { |av| av.include?(ev.to_s.downcase) } }
        else
          actual_value.to_s == expected_value.to_s
        end
      end
    end

    # Exactly the expected corrections, in any order: right number, right
    # dilution, and nothing the user didn't say, because every field ends up on
    # the tube. "200K" in one field is as good as "200" and "K".
    def corrections_match?(expected, actual)
      return false unless actual.is_a?(Array) && actual.size == expected.size && actual.all?(Hash)

      expected.all? do |wanted|
        given = actual.find { |correction| correction["index"].to_i == wanted["index"] }
        next false unless given

        names = [ wanted, given ].map { |correction| correction["name"].to_s.strip.downcase }
        dilutions = [ wanted, given ].map { |correction| ::Vision::Tube.canonical_dilution(correction["potency"], correction["scale"]) }
        same_name = names[0].empty? ? names[1].empty? : names[1].present? && (names[0].include?(names[1]) || names[1].include?(names[0]))
        same_name && dilutions[0] == dilutions[1]
      end
    end

    # Sets the server-side pending state a golden case asks for, using the
    # same keys AiRouter itself writes (pending_prescription/pending_adjustment
    # are presence-checked, not content-checked — see
    # AiRouter#context_flags_line). pending_scan requires a real ScanSession
    # and isn't supported by the harness yet; flagging it is a no-op with a
    # warning rather than a silent miss.
    def apply_pending_flags!(conversation, flags)
      return unless flags.is_a?(Hash)

      conversation.update_state!("pending_prescription" => { "stub" => true }) if flags["pending_prescription"]
      conversation.update_state!("pending_adjustment" => { "stub" => true }) if flags["pending_adjustment"]
      if flags["pending_scan"]
        Rails.logger.warn("eval:router — pending_scan flag requested but not supported by the harness (needs a real ScanSession); ignoring")
      end
    end

    # Routes one message through the EXACT same message-build + parse +
    # whitelist path production uses (Telegram::AiRouter#build_messages /
    # #parse_action / #validate_action are private, so `send` is used here the
    # same way the existing adapter/router test suites already do — this task
    # must not edit ai_router.rb to make them public). Returns
    # [raw_llm_content, validated_action_or_nil, "provider/model"]; nil action
    # means no provider answered (:timeout/:error), not a parse/whitelist miss.
    def route(user, message, pending_flags, history: [])
      conversation = user.telegram_conversations.create!(
        chat_id: "eval-harness",
        flow: "ai_chat",
        state: { "messages" => [ *history, message ].map { |text| { "role" => "user", "content" => text } } },
        expires_at: 30.minutes.from_now
      )
      apply_pending_flags!(conversation, pending_flags)

      router = Telegram::AiRouter.new(user, "eval-harness")
      messages = router.send(:build_messages, conversation)
      client = Telegram::LlmClient.new
      content = client.chat(messages)
      return [ content, nil, nil ] unless content.is_a?(String)

      action = router.send(:parse_action, content)
      action = router.send(:validate_action, action)
      [ content, action, client.answered_by ]
    end
  end

  module Vision
    module_function

    # Normalizes a (name, potency, scale) row into a comparable triple —
    # case/whitespace-insensitive on name, canonical-uppercase on scale — so
    # golden YAML authored by a human lines up with adapter output.
    def triple(name, potency, scale)
      [ name.to_s.strip.downcase, potency.to_s.strip, scale.to_s.strip.upcase ]
    end
  end
end

namespace :eval do
  desc "Score Telegram::AiRouter intent routing against test/fixtures/files/eval/router_golden.jsonl (hits the real router LLM; not run in CI)"
  task router: :environment do
    require "json"

    golden_path = Rails.root.join("test/fixtures/files/eval/router_golden.jsonl")
    unless File.exist?(golden_path)
      puts "eval:router — no golden file at #{golden_path}, skipping."
      next
    end

    unless EvalHarness.provider_configured?
      puts "eval:router — #{EvalHarness::NO_PROVIDER}"
      next
    end

    cases = File.readlines(golden_path).map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
    if cases.empty?
      puts "eval:router — golden file is empty, nothing to score."
      next
    end

    results = []

    ActiveRecord::Base.transaction do
      family = Family.create!(name: "Eval Harness Family", low_stock_threshold_percent: 20)
      user = User.create!(
        email: "eval-harness-#{SecureRandom.hex(6)}@example.invalid",
        password: SecureRandom.hex(12),
        family: family
      )

      cases.each_with_index do |c, i|
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        begin
          content, action, answered_by = EvalHarness::Router.route(user, c["message"], c["pending_flags"], history: Array(c["history"]))
        rescue => e
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
          puts "##{i + 1} ERROR (#{elapsed.round(2)}s) #{c["message"].inspect} — #{e.class}: #{e.message}"
          results << { pass: false, elapsed: elapsed }
          next
        end
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0

        if action.nil?
          puts "##{i + 1} FAIL (#{elapsed.round(2)}s) #{c["message"].inspect} — LLM transport returned #{content.inspect}"
          results << { pass: false, elapsed: elapsed }
          next
        end

        action_ok = action["action"] == c["expected_action"]
        params_ok = EvalHarness::Router.subset_match?(c["expected_params_subset"], action["params"])
        pass = action_ok && params_ok

        status = pass ? "PASS" : "FAIL"
        puts "##{i + 1} #{status} (#{elapsed.round(2)}s, #{answered_by}) #{c["message"].inspect} -> #{action["action"].inspect} #{action["params"].inspect} " \
             "(expected #{c["expected_action"].inspect} #{c["expected_params_subset"].inspect})"
        results << { pass: pass, elapsed: elapsed }
      end

      # Never persist the eval user/family/conversations into the real DB.
      raise ActiveRecord::Rollback
    end

    passed = results.count { |r| r[:pass] }
    total = results.length
    mean_latency = total.positive? ? results.sum { |r| r[:elapsed] } / total : 0.0
    pass_rate = total.positive? ? (100.0 * passed / total) : 0.0
    puts "\neval:router — #{passed}/#{total} passed (#{pass_rate.round(1)}%), mean latency #{mean_latency.round(2)}s"
  end

  desc "Score the vision adapter's (name,potency,scale) extraction (post-normalizer) against test/fixtures/files/eval/vision_golden.yml (hits the real vision API; not run in CI)"
  task vision: :environment do
    require "yaml"

    golden_path = Rails.root.join("test/fixtures/files/eval/vision_golden.yml")
    unless File.exist?(golden_path)
      puts "eval:vision — no golden file at #{golden_path}, skipping."
      next
    end

    golden = YAML.safe_load_file(golden_path)
    if golden.blank?
      puts "eval:vision — golden set is empty (see test/fixtures/files/eval/README.md to add photos + expectations); no-op."
      next
    end

    unless EvalHarness.provider_configured?
      puts "eval:vision — #{EvalHarness::NO_PROVIDER}"
      next
    end

    adapter = Vision::Adapter.instance
    totals = { tp: 0, fp: 0, fn: 0 }
    scored_any = false

    golden.each do |filename, expected_rows|
      image_path = Rails.root.join("test/fixtures/files/eval", filename)
      unless File.exist?(image_path)
        puts "#{filename} SKIP — image not found at #{image_path} (see test/fixtures/files/eval/README.md)"
        next
      end

      expected = Array(expected_rows).map { |r| EvalHarness::Vision.triple(r["name"], r["potency"], r["scale"]) }.to_set
      base64_image = Base64.strict_encode64(File.binread(image_path))

      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      items = begin
        adapter.analyze(base64_image)
      rescue => e
        puts "#{filename} ERROR — #{e.class}: #{e.message}"
        next
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
      scored_any = true

      # Mirrors ProcessScanJob's actual pipeline: the adapter's own dictionary
      # match already ran inside parse_response; RemedyNormalizer.normalize is
      # the second, final pass applied to every scan item before it is shown
      # to the user (see app/jobs/process_scan_job.rb). Unclear tubes claim no
      # dilution, so they count as missed, never as wrong.
      unclear, clear = items.partition { |i| i[:unclear] }
      actual = clear.map { |i| EvalHarness::Vision.triple(RemedyNormalizer.normalize(i[:remedy_name]), i[:potency], i[:scale]) }.to_set

      tp = (expected & actual).size
      fp = (actual - expected).size
      fn = (expected - actual).size
      totals[:tp] += tp
      totals[:fp] += fp
      totals[:fn] += fn

      precision = (tp + fp).zero? ? 1.0 : tp.to_f / (tp + fp)
      recall = (tp + fn).zero? ? 1.0 : tp.to_f / (tp + fn)
      puts "#{filename} (#{elapsed.round(1)}s, #{adapter.answered_by}): precision=#{precision.round(2)} recall=#{recall.round(2)} tp=#{tp} fp=#{fp} fn=#{fn} unclear=#{unclear.size}"
    end

    unless scored_any
      puts "eval:vision — no fixture images found for the golden set entries; nothing scored."
      next
    end

    tp, fp, fn = totals[:tp], totals[:fp], totals[:fn]
    precision = (tp + fp).zero? ? 1.0 : tp.to_f / (tp + fp)
    recall = (tp + fn).zero? ? 1.0 : tp.to_f / (tp + fn)
    puts "\neval:vision — overall precision=#{precision.round(2)} recall=#{recall.round(2)} (tp=#{tp} fp=#{fp} fn=#{fn})"
  end
end
