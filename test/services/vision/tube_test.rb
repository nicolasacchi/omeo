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
      "remedy_name" => [ nil, "  ", "?", 5, { "a" => 1 }, "Z" * 121 ],
      "potency" => [ nil, "abc", "30CH K", "12345" ],
      "scale" => [ nil, "Q", "MK" ],
      "brand" => [ 5, [ "Boiron" ], "B" * 101 ],
      "tube_type" => [ "pills", 1 ],
      "confidence" => [ "high", -0.1, 1.1, [] ],
      "estimated_granules" => [ 0, 2001, -5, 80.5, "80" ],
      "unclear" => [ "yes", "true", 1 ],
      "note" => [ 5, [ "green cap" ], "n" * 201 ]
    }.each do |field, values|
      values.each { |value| assert_equal [ field ], tube(field => value).errors.keys, "#{field}=#{value.inspect}" }
    end
  end

  test "accepts the boundaries" do
    {
      "remedy_name" => [ "Z" * 120 ], "brand" => [ "B" * 100, "" ], "tube_type" => %w[granules globuli],
      "confidence" => [ 0, 1, 0.5 ], "estimated_granules" => [ 1, 2000 ],
      "unclear" => [ nil, true, false ], "note" => [ nil, "", "n" * 200 ]
    }.each do |field, values|
      values.each { |value| assert_empty tube(field => value).errors, "#{field}=#{value.inspect}" }
    end
  end

  test "sloppy side fields don't stop a tube from being identified, and are cleaned up" do
    sloppy = tube("brand" => { "name" => "Boiron" }, "tube_type" => "pills", "confidence" => 9)
    assert sloppy.identified?
    assert_equal [ nil, "granules", 1.0 ], sloppy.to_h.values_at(:brand, :tube_type, :confidence)

    [ { "remedy_name" => " " }, { "remedy_name" => "?" }, { "potency" => "abc" }, { "scale" => "Q" } ].each do |bad|
      refute tube(bad).identified?, bad.inspect
    end
  end

  test "an unclear tube may lack potency, scale and a readable name" do
    unclear = tube("remedy_name" => "?", "potency" => nil, "scale" => nil, "unclear" => true, "note" => " green cap ")
    assert_empty unclear.errors
    assert_equal [ "?", nil, nil, true, "green cap" ], unclear.to_h.values_at(:remedy_name, :potency, :scale, :unclear, :note)

    assert_equal [ "30", nil ], tube("scale" => nil, "unclear" => true).to_h.values_at(:potency, :scale)
  end

  test "what is given for an unclear tube must be valid" do
    { "potency" => "3?", "scale" => "Q", "remedy_name" => " " }.each do |field, value|
      assert_equal [ field ], tube(field => value, "unclear" => true).errors.keys
    end
  end

  test "an unclear name is kept as written instead of matching another remedy" do
    fragment = { "remedy_name" => " Ferrum " }
    assert_equal "Ferrum", tube(fragment.merge("unclear" => true)).to_h[:remedy_name]
    assert_equal "Ferrum", tube(fragment.merge("potency" => nil)).to_h[:remedy_name]
    assert_equal "Ferrum Metallicum", tube(fragment).to_h[:remedy_name]
  end

  test "a label gives the same name as typing it by hand" do
    {
      "Mercurius" => "Mercurius Solubilis", "Calcarea" => "Calcarea Carbonica", "Iris" => "Iris Versicolor",
      "Cuprum" => "Cuprum Metallicum", "Chin." => "China Rubra", "Cocc." => "Cocculus Indicus",
      "Kali Bich" => "Kalium Bichromicum", "Alumen" => "Alumen", "Solidago" => "Solidago Virgaurea", "Natrum" => "Natrum"
    }.each do |written, name|
      assert_equal name, tube("remedy_name" => written).to_h[:remedy_name], written
      assert_equal name, RemedyNormalizer.normalize(written), written
    end
  end
end
