require "test_helper"

class Vision::BaseAdapterTest < ActiveSupport::TestCase
  setup do
    @adapter = Vision::BaseAdapter.new
  end

  def parse(*items)
    @adapter.send(:parse_response, items.to_json)
  end

  # [ potency, scale ] of the parsed tube, or nil when it is unclear.
  def dilution(potency, scale)
    tube = parse({ remedy_name: "Sulphur", potency: potency, scale: scale }).sole
    tube.values_at(:potency, :scale) unless tube[:unclear]
  end

  test "parse_response accepts canonical scale + potency" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "30", out[0][:potency]
    assert_equal "CH", out[0][:scale]
  end

  test "reads a high-potency code given as the scale" do
    {
      [ nil, "MK" ] => "MK", [ "", "MK" ] => "MK", [ "1", "MK" ] => "MK", [ 1, "MK" ] => "MK",
      [ "10", "MK" ] => "XMK", [ 50, "mk" ] => "LMK",
      [ "MK", "MK" ] => "MK", [ "XMK", "XMK" ] => "XMK", [ "LMK", "LMK" ] => "LMK",
      [ nil, "XMK" ] => "XMK", [ "", "LMK" ] => "LMK", [ "1MK", "MK" ] => "MK",
      [ "1M", "K" ] => "MK", [ "10M", "K" ] => "XMK", [ "50 m", "k" ] => "LMK"
    }.each do |(potency, scale), code|
      assert_equal [ code, "K" ], dilution(potency, scale), "potency=#{potency.inspect} scale=#{scale.inspect}"
    end
  end

  test "reads a high-potency code written with a number in the potency" do
    { "1MK" => "MK", "10MK" => "XMK", "50MK" => "LMK", "10 mk" => "XMK" }.each do |potency, code|
      [ nil, "K" ].each do |scale|
        assert_equal [ code, "K" ], dilution(potency, scale), "potency=#{potency.inspect} scale=#{scale.inspect}"
      end
    end
  end

  test "splits a scale glued to the potency when the scale is blank or equal" do
    {
      [ "30CH", nil ] => %w[30 CH], [ "30CH", "CH" ] => %w[30 CH], [ "30 ch", "Ch" ] => %w[30 CH],
      [ "200 K", "" ] => %w[200 K], [ "200K", "K" ] => %w[200 K],
      [ "6LM", nil ] => %w[6 LM], [ "6LM", "LM" ] => %w[6 LM],
      [ "6DH", nil ] => %w[6 DH], [ "6D", nil ] => %w[6 D], [ "6X", "X" ] => %w[6 X]
    }.each do |(potency, scale), expected|
      assert_equal expected, dilution(potency, scale), "potency=#{potency.inspect} scale=#{scale.inspect}"
    end
  end

  test "keeps the tube as unclear when its dilution is conflicting, incomplete or not a dilution" do
    [
      [ "abc", "CH" ], [ "abc", nil ], [ "30", "Q" ], [ "30CH", "K" ], [ "10MK", "CH" ], [ "30", "MK" ],
      [ "10", "XMK" ], [ "30", nil ], [ nil, "CH" ], [ "CH", "CH" ], [ nil, nil ]
    ].each do |potency, scale|
      assert_nil dilution(potency, scale), "potency=#{potency.inspect} scale=#{scale.inspect}"
    end
  end

  test "separates clear, unclear and nameless tubes in one answer" do
    out = parse(
      { remedy_name: "Belladonna", potency: "30", scale: "CH" },
      { remedy_name: "Nux Vomica", potency: nil, scale: "CH", note: "sticker over the number" },
      { remedy_name: "Sulphur", potency: "3?", scale: "CH" },
      { remedy_name: nil, potency: "9", scale: "CH" },
      "not a tube"
    )

    clear, unclear = out.partition { |tube| !tube[:unclear] }
    assert_equal [ [ "Belladonna", "30", "CH" ] ], clear.map { |tube| tube.values_at(:remedy_name, :potency, :scale) }
    assert_equal [
      [ "Nux Vomica", nil, "CH", "sticker over the number" ],
      [ "Sulphur", nil, "CH", '"3? CH"' ]
    ], unclear.map { |tube| tube.values_at(:remedy_name, :potency, :scale, :note) }
  end

  test "an unusable scale is dropped, while the potency and the model's own note are kept" do
    tube = parse({ remedy_name: "Sulphur", potency: "30", scale: "Q", note: "red cap" }).sole
    assert_equal [ "30", nil, true, '"30 Q", red cap' ], tube.values_at(:potency, :scale, :unclear, :note)
  end

  test "the note of an unclear tube never exceeds what a scan item can store" do
    tube = parse({ remedy_name: "Sulphur", potency: "abc", scale: "CH", note: "x" * 300 }).sole
    assert_operator tube[:note].length, :<=, 200
    assert tube[:note].start_with?('"abc CH"')
  end

  test "a complete tube the model itself doubts stays unclear with its potency" do
    tube = parse({ remedy_name: "Vomica", potency: "30", scale: "CH", unclear: true, note: "first word hidden" }).sole
    assert_equal [ "30", "CH", true, "first word hidden" ], tube.values_at(:potency, :scale, :unclear, :note)
  end

  test "a tube named ? is unclear even with a readable potency" do
    tube = parse({ remedy_name: "?", potency: "30", scale: "CH" }).sole
    assert_equal [ "?", "30", "CH", true ], tube.values_at(:remedy_name, :potency, :scale, :unclear)
  end

  test "parse_response writes high-potency codes in one notation" do
    raw = '[
      {"remedy_name":"Nux Vomica","potency":"1M","scale":"K","brand":"Boiron","confidence":0.9},
      {"remedy_name":"Sulphur","potency":"MK","scale":"K","brand":"Boiron","confidence":0.9},
      {"remedy_name":"Lycopodium","potency":"XMK","scale":"K","brand":"Boiron","confidence":0.9}
    ]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 3, out.length
    assert_equal %w[MK MK XMK], out.map { |i| i[:potency] }
  end

  test "parse_response upcases scale" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"ch","brand":null,"confidence":0.5}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "CH", out[0][:scale]
  end

  test "parse_response salvages a truncated array, recovering the complete objects" do
    # Two complete tubes, then a third object cut off mid-write (no closing brace/bracket).
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9},' \
          '{"remedy_name":"Nux Vomica","potency":"200","scale":"K","brand":"Boiron","confidence":0.8},' \
          '{"remedy_name":"Arnica","potency":"9","sca'
    out = @adapter.send(:parse_response, raw)
    assert_equal 2, out.length, "should recover the two complete tubes from the truncated array"
    assert_equal "Belladonna", out[0][:remedy_name]
    assert_equal "200", out[1][:potency]
  end

  test "parse_response coerces a single tube object into a one-element array" do
    raw = '{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9}'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "CH", out[0][:scale]
  end

  test "parse_response unwraps a {tubes:[...]} wrapper object" do
    raw = '{"tubes":[{"remedy_name":"Belladonna","potency":"30","scale":"CH","brand":"Boiron","confidence":0.9}]}'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
  end

  test "parse_response logs a warning when it skips a tube without a name" do
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    assert_empty parse({ remedy_name: " ", potency: "30", scale: "CH" })
    assert_match(/Vision: skipping/, io.string)
  ensure
    Rails.logger = original
  end

  # --- unparseable vs. genuinely-empty taxonomy ---------------------

  test "parse_response raises Vision::TransientError on unparseable non-blank content" do
    assert_raises(Vision::TransientError) do
      @adapter.send(:parse_response, "not json at all")
    end
  end

  test "parse_response returns [] without raising when the model genuinely returns an empty array" do
    out = @adapter.send(:parse_response, "[]")
    assert_equal [], out
  end

  test "parse_response raises Vision::TransientError on blank or fence-only content" do
    [ "   ", "```json\n```" ].each do |raw|
      assert_raises(Vision::TransientError, raw.inspect) { @adapter.send(:parse_response, raw) }
    end
  end

  # --- per-item field clamps -----------------------------------------

  test "parse_response clamps an out-of-range confidence (9) to 1.0" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":9}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 1.0, out[0][:confidence]
  end

  test "parse_response defaults a non-numeric confidence (\"high\") to 0.5" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":"high"}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 0.5, out[0][:confidence]
  end

  test "parse_response preserves an in-range numeric confidence (0.93)" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.93}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal 0.93, out[0][:confidence]
  end

  test "parse_response nils out a non-string (Hash) brand" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.9,"brand":{"name":"Boiron"}}]'
    out = @adapter.send(:parse_response, raw)
    assert_nil out[0][:brand]
  end

  test "parse_response truncates an oversized brand string to 100 chars" do
    long_brand = "B" * 150
    raw = %([{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.9,"brand":"#{long_brand}"}])
    out = @adapter.send(:parse_response, raw)
    assert_equal 100, out[0][:brand].length
  end

  test "parse_response defaults an unrecognized tube_type to granules" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.9,"tube_type":"weird"}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal "granules", out[0][:tube_type]
  end

  test "parse_response accepts the globuli tube_type" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.9,"tube_type":"globuli"}]'
    out = @adapter.send(:parse_response, raw)
    assert_equal "globuli", out[0][:tube_type]
  end

  test "parse_response truncates an oversized remedy_name to 120 chars before matching" do
    long_name = "Z" * 130
    raw = %([{"remedy_name":"#{long_name}","potency":"30","scale":"CH","confidence":0.9}])
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal 120, out[0][:remedy_name].length
  end

  # --- salvage + fence-strip fallback ----------------------------

  test "parse_response salvage keeps the final tube when only the closing ] is missing" do
    raw = '[{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.9},' \
          '{"remedy_name":"Arnica","potency":"9","scale":"CH","confidence":0.8}'
    out = @adapter.send(:parse_response, raw)
    assert_equal 2, out.length, "the fully-written final tube should survive salvage"
    assert_equal "Arnica Montana", out[1][:remedy_name] # fuzzy matched from dictionary
  end

  test "parse_response accepts repeated keys and comments, also in a truncated array" do
    raw = <<~TEXT
      [{"remedy_name":"Belladonna","potency":"30","scale":"CH","confidence":0.5,"confidence":0.9}, // top left
      {"remedy_name":"Nux Vomica","potency":"200","scale":"K"},
      {"remedy_name":"Arn
    TEXT
    out = @adapter.send(:parse_response, raw)
    assert_equal [ "Belladonna", "Nux Vomica" ], out.pluck(:remedy_name)
    assert_equal 0.9, out[0][:confidence]
  end

  test "parse_response parses JSON fenced with a prose prefix the anchored strip can't remove" do
    raw = "Here is the result:\n```json\n[{\"remedy_name\":\"Belladonna\",\"potency\":\"30\",\"scale\":\"CH\",\"confidence\":0.9}]\n```"
    out = @adapter.send(:parse_response, raw)
    assert_equal 1, out.length
    assert_equal "Belladonna", out[0][:remedy_name]
  end
end
