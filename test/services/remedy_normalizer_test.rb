require "test_helper"

class RemedyNormalizerTest < ActiveSupport::TestCase
  test "normalizes titlecase" do
    assert_equal "Belladonna", RemedyNormalizer.normalize("belladonna")
    assert_equal "Arnica Montana", RemedyNormalizer.normalize("arnica montana")
  end

  test "expands abbreviations" do
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Nux Vom.")
    assert_equal "Cuprum Arsenicicum", RemedyNormalizer.normalize("CUPRUM ARSENICOSUM")
    assert_equal "Hamamelis Virginiana", RemedyNormalizer.normalize("Hamamelis Virginica")
    assert_equal "Robinia Pseudo-acacia", RemedyNormalizer.normalize("Robinia pseudacacia")
    assert_equal "Coninum", RemedyNormalizer.normalize("Coninum")
    assert_equal "Belladonna", RemedyNormalizer.normalize("Bell.")
    assert_equal "Arnica Montana", RemedyNormalizer.normalize("Arn.")
  end

  test "every abbreviation and variant gives a name of the dictionary" do
    RemedyNormalizer::ABBREVIATIONS.each do |written, name|
      assert_includes RemedyDictionary::REMEDIES, name
      assert_equal name, RemedyNormalizer.normalize(written), written
    end
  end

  test "the names other makers and languages use give the stored name" do
    {
      "Calcium Carbonicum" => "Calcarea Carbonica", "Calcium Carb. Hahn." => "Calcarea Carbonica",
      "Calcium Carbonicum Hahnemanni" => "Calcarea Carbonica", "Calcium phosphoricum" => "Calcarea Phosphorica",
      "Calcium fluoratum" => "Calcarea Fluorica", "Barium carbonicum" => "Baryta Carbonica",
      "Magnesium phosphoricum" => "Magnesia Phosphorica", "Natrium sulfuricum" => "Natrum Sulphuricum",
      "Natrium chloratum" => "Natrum Muriaticum", "Kalium jodatum" => "Kalium Iodatum", "Acidum phosphoricum" => "Phosphoricum Acidum",
      "Hepar Sulfuris" => "Hepar Sulphuris Calcareum", "Lachesis Mutans" => "Lachesis Mutus", "Lachesis Muta" => "Lachesis Mutus",
      "Cinnabaris" => "Cinnabar", "Thuya" => "Thuja Occidentalis", "Camomilla" => "Chamomilla", "Ipeca" => "Ipecacuanha"
    }.each { |written, name| assert_equal name, RemedyNormalizer.normalize(written), written }
  end

  test "a name it can't place stays as written" do
    { "Natrum" => "Natrum", "tuberculinum  aviaire" => "Tuberculinum Aviaire", "Zincum Fictum" => "Zincum Fictum" }.each do |written, name|
      assert_equal name, RemedyNormalizer.normalize(written)
    end
  end

  test "strips whitespace" do
    assert_equal "Belladonna", RemedyNormalizer.normalize("  Belladonna  ")
  end

  test "returns nil for blank input" do
    assert_nil RemedyNormalizer.normalize("")
    assert_nil RemedyNormalizer.normalize(nil)
  end

  test "handles Telegram autocorrect victims (Mix/Mux → Nux Vomica)" do
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Mix")
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("mix vomica")
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Mux")
    assert_equal "Nux Vomica", RemedyNormalizer.normalize("Mux Vomica")
  end

  test "logs an audit line when an abbreviation rewrites the input" do
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    RemedyNormalizer.normalize("Mix Vomica")
    assert_match(/RemedyNormalizer: "Mix Vomica" → "Nux Vomica"/, io.string)
  ensure
    Rails.logger = original
  end
end
