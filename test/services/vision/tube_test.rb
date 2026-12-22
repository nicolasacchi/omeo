require "test_helper"

class Vision::TubeTest < ActiveSupport::TestCase
  VALID = { "remedy_name" => "Belladonna", "potency" => "30", "scale" => "CH" }.freeze

  def tube(overrides = {})
    Vision::Tube.new(VALID.merge(overrides))
  end

  test "normalizes the name and the dilution" do
    reading = tube("remedy_name" => " belladona ", "potency" => 10, "scale" => "mk").to_h
    assert_equal [ "Belladonna", "XMK", "K" ], reading.values_at(:remedy_name, :potency, :scale)

    reading = tube("potency" => "30CH", "scale" => nil).to_h
    assert_equal %w[30 CH], reading.values_at(:potency, :scale)
  end

  test "optional fields may be missing" do
    assert_empty tube.errors
    assert_equal [ nil, "granules", 0.5 ], tube.to_h.values_at(:brand, :tube_type, :confidence)
    assert_nil tube.estimated_granules
  end

  test "names every bad field" do
    {
      "remedy_name" => [ nil, "  ", 5, { "a" => 1 }, "Z" * 121 ],
      "potency" => [ nil, "abc", "30CH K", "12345" ],
      "scale" => [ nil, "Q", "MK" ],
      "brand" => [ 5, [ "Boiron" ], "B" * 101 ],
      "tube_type" => [ "pills", 1 ],
      "confidence" => [ "high", -0.1, 1.1, [] ],
      "estimated_granules" => [ 0, 2001, -5, 80.5, "80" ]
    }.each do |field, values|
      values.each { |value| assert_equal [ field ], tube(field => value).errors.keys, "#{field}=#{value.inspect}" }
    end
  end

  test "accepts the boundaries" do
    {
      "remedy_name" => [ "Z" * 120 ], "brand" => [ "B" * 100, "" ], "tube_type" => %w[granules globuli],
      "confidence" => [ 0, 1, 0.5 ], "estimated_granules" => [ 1, 2000 ]
    }.each do |field, values|
      values.each { |value| assert_empty tube(field => value).errors, "#{field}=#{value.inspect}" }
    end
  end

  test "sloppy side fields don't stop a tube from being identified, and are cleaned up" do
    sloppy = tube("brand" => { "name" => "Boiron" }, "tube_type" => "pills", "confidence" => 9)
    assert sloppy.identified?
    assert_equal [ nil, "granules", 1.0 ], sloppy.to_h.values_at(:brand, :tube_type, :confidence)

    [ { "remedy_name" => " " }, { "potency" => "abc" }, { "scale" => "Q" } ].each do |bad|
      refute tube(bad).identified?, bad.inspect
    end
  end
end
