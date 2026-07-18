require "test_helper"

# CI-safe regression harness for Vision::BaseAdapter#parse_response.
#
# Purpose: the next prompt/provider change (see doc/eval-harness.md) should be
# measurable against a fixed set of REAL-SHAPED raw vision responses, not
# re-verified by hand. Each fixture under test/fixtures/files/llm/ captures one
# response shape actually seen (or plausible) from a vision provider; this test
# feeds every one through the exact parsing entrypoint ProcessScanJob uses
# (Vision::BaseAdapter#parse_response, invoked the same way the existing
# test/services/vision/base_adapter_test.rb does: `adapter.send(:parse_response,
# raw)`, since it is a private method and this suite must not edit
# base_adapter.rb to make it public) and pins the resulting item count/shape.
#
# No network, no Vips, no ActiveRecord writes — pure string-in/array-out, so it
# is safe under Rails' parallel (forked) test workers.
class Vision::ParseRegressionTest < ActiveSupport::TestCase
  FIXTURE_DIR = Rails.root.join("test/fixtures/files/llm")

  setup do
    @adapter = Vision::BaseAdapter.new
  end

  def fixture(name)
    File.read(FIXTURE_DIR.join(name))
  end

  def parse(raw)
    @adapter.send(:parse_response, raw)
  end

  test "(a) clean JSON array parses both tubes" do
    out = parse(fixture("clean_array.txt"))
    assert_equal 2, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
    assert_equal "30", out[0][:potency]
    assert_equal "CH", out[0][:scale]
    assert_equal "Arnica Montana", out[1][:remedy_name]
  end

  test "(b) markdown-fenced array parses both tubes" do
    out = parse(fixture("fenced_array.txt"))
    assert_equal 2, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
  end

  test "(c) fenced array with a prose prefix ('Here is the JSON:') parses both tubes" do
    # parse_response's anchored `\A```(?:json)?\s*` fence-strip can't remove a
    # prose preamble before the fence, but the outer-bracket slice fallback
    # (parse_json_lenient -> slice_to_outer_brackets) recovers it by slicing
    # from the first "[" to the last "]" — pin that here since it is exactly
    # the shape real chat models produce despite "no preamble" instructions.
    out = parse(fixture("fenced_with_prose_prefix.txt"))
    assert_equal 2, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
    assert_equal "Arnica Montana", out[1][:remedy_name]
  end

  test "(d) truncated array salvages the complete leading tubes" do
    out = parse(fixture("truncated_array.txt"))
    assert_equal 2, out.length, "should recover the two complete tubes before the cutoff"
    assert_equal "Belladonna", out[0][:remedy_name]
    assert_equal "Nux Vomica", out[1][:remedy_name]
    assert_equal "200", out[1][:potency]
  end

  test "(e) {tubes:[...]} wrapper object is unwrapped" do
    out = parse(fixture("wrapper_object.txt"))
    assert_equal 2, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
    assert_equal "Sulphur", out[1][:remedy_name]
  end

  test "(f) empty array is a legitimate zero-tube result, not an error" do
    out = parse(fixture("empty_array.txt"))
    assert_equal [], out
  end

  # Coordination note: the review's "Evals" section flagged that non-blank,
  # unparseable content should RAISE Vision::TransientError (so ProcessScanJob
  # retries instead of silently recording an empty scan) rather than being
  # swallowed into `[]` — matching the taxonomy documented on
  # Vision::TransientError itself ("an empty result array now unambiguously
  # means 'the model genuinely found nothing', never 'the call failed'"). That
  # change has since landed in base_adapter.rb, so this pins the RAISING
  # behavior rather than the empty-array one the harness was written against.
  test "(g) pure garbage/non-JSON prose raises Vision::TransientError (never silently empty)" do
    assert_raises(Vision::TransientError) do
      parse(fixture("garbage_prose.txt"))
    end
  end
end
