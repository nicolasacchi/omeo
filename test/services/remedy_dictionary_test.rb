require "test_helper"

class RemedyDictionaryTest < ActiveSupport::TestCase
  test "exact match case-insensitive" do
    assert_equal "Belladonna", RemedyDictionary.find_match("Belladonna")
    assert_equal "Belladonna", RemedyDictionary.find_match("belladonna")
    assert_equal "Belladonna", RemedyDictionary.find_match("BELLADONNA")
  end

  test "a beginning completes only when it fits a single remedy" do
    {
      "Arnica" => "Arnica Montana", "Solidago" => "Solidago Virgaurea", "Sulphur Iod" => "Sulphur Iodatum",
      "Mercurius Corr." => "Mercurius Corrosivus", "Aurum mur. natr." => "Aurum Muriaticum Natronatum"
    }.each { |written, name| assert_equal name, RemedyDictionary.find_match(written), written }

    [ "Natrum", "Kalium", "Rhus", "Calcarea S" ].each { |fragment| assert_nil RemedyDictionary.find_match(fragment), fragment }
  end

  test "the abbreviation decides a beginning that fits several remedies" do
    { "Cocc" => "Cocculus Indicus", "Calc" => "Calcarea Carbonica", "Kali-c" => "Kalium Carbonicum" }.each do |written, name|
      assert_equal name, RemedyDictionary.find_match(written)
    end
  end

  test "one slip per word is forgiven" do
    {
      "Belladona" => "Belladonna", "Sulfur" => "Sulphur", "Rhus Toxicodendrum" => "Rhus Toxicodendron",
      "Natrun Muriaticun" => "Natrum Muriaticum", "Magnesia Phosphoricum" => "Magnesia Phosphorica",
      "Gelsenium" => "Gelsemium Sempervirens"
    }.each { |written, name| assert_equal name, RemedyDictionary.find_match(written), written }
  end

  test "a spelling equally close to two remedies is not decided" do
    [ "Cinna", "Caina" ].each { |written| assert_nil RemedyDictionary.find_match(written), written }
  end

  test "returns nil for no match" do
    assert_nil RemedyDictionary.find_match("NotARemedy")
    assert_nil RemedyDictionary.find_match("")
    assert_nil RemedyDictionary.find_match(nil)
  end

  test "a remedy is never taken for one with a similar name" do
    [ "Alumen", "Luteinum", "Tuberculinum Residuum", "Kalium Citricum", "Citricum Acidum", "Carboneum" ].each do |name|
      assert_equal name, RemedyDictionary.find_match(name)
    end
    [ "Tuberculinum Aviaire", "Sulphur Chloratum", "Platina Muriatica", "Cuprum Sulphuricum" ].each do |unknown|
      assert_nil RemedyDictionary.find_match(unknown), unknown
    end
  end

  test "the dilution, the maker and the form after the name are ignored" do
    {
      "Belladonna 30CH" => "Belladonna", "Belladonna Boiron 30 CH" => "Belladonna", "Belladonna granuli" => "Belladonna",
      "Sulphur MK" => "Sulphur", "Sulphur Iodatum 30CH" => "Sulphur Iodatum", "Alumina Silicata 200" => "Alumina Silicata",
      "Tuberculinum Bovinum 1M" => "Tuberculinum Bovinum", "Merc. c. 30CH" => "Mercurius Corrosivus",
      "Eucalyptus Globulus 6CH" => "Eucalyptus Globulus"
    }.each { |written, name| assert_equal name, RemedyDictionary.find_match(written), written }
  end

  test "every name means itself, however its case and dilution are written" do
    RemedyDictionary::REMEDIES.each do |name|
      [ name, name.upcase, "#{name} 30CH" ].each { |written| assert_equal name, RemedyDictionary.find_match(written) }
    end
  end

  test "both spellings of a potassium remedy give one name" do
    assert_empty RemedyDictionary::REMEDIES.grep(/\AKali /)
    RemedyDictionary::REMEDIES.grep(/\AKalium /).each do |name|
      assert_equal name, RemedyDictionary.exact(name.sub("Kalium", "Kali"))
    end
  end

  test "exact knows complete names and variants, ignoring case and spaces, and never guesses" do
    {
      " nux  VOMICA " => "Nux Vomica", "nuxvomica" => "Nux Vomica", "Nux Vom." => "Nux Vomica", "Calcarea" => "Calcarea Carbonica",
      "Natrum Sulfuricum" => "Natrum Sulphuricum", "Acidum Nitricum" => "Nitricum Acidum"
    }.each { |written, name| assert_equal name, RemedyDictionary.exact(written), written }

    [ nil, "", "Natrum", "Bella", "Beladonna", "Nux Vomica 30CH" ].each { |text| assert_nil RemedyDictionary.exact(text), text.inspect }
  end

  test "identifies? accepts names, variants and the start of a single name" do
    %w[Alumen Lachesis Calcarea Bella].each { |text| assert RemedyDictionary.identifies?(text), text }
    [ "Natrum", "Vomica", "Cocc", "?" ].each { |text| refute RemedyDictionary.identifies?(text), text }
  end

  test "search ranks the exact name, then beginnings, then later words" do
    assert_equal [ "Sulphur", "Sulphur Iodatum" ], RemedyDictionary.search("sulphur").first(2)
    assert_equal [ "Belladonna", "Bellis Perennis" ], RemedyDictionary.search("Bell")
    assert_equal "Nux Vomica", RemedyDictionary.search("vomica").first
  end

  test "search puts the name an abbreviation stands for first" do
    assert_equal "Nux Vomica", RemedyDictionary.search("Nux-v.").first
    assert_equal "Sulphur", RemedyDictionary.search("Sulfur").first
  end

  test "search understands other spellings of a beginning" do
    assert_equal [ "Kalium Iodatum" ], RemedyDictionary.search("Kali Iod")
    assert_equal "Calcarea Phosphorica", RemedyDictionary.search("Calcium Phos").first
  end

  test "search finds misspelled names, closest first, also from their first word" do
    assert_equal "Stramonium", RemedyDictionary.search("Stramonum").first
    assert_equal "Arnica Montana", RemedyDictionary.search("Arnika").first
  end

  test "search answers nothing for an empty query and at most the limit" do
    assert_equal [], RemedyDictionary.search(nil)
    assert_equal [], RemedyDictionary.search("  ")
    assert_equal [], RemedyDictionary.search("zzzzzzzz")
    assert_equal 3, RemedyDictionary.search("a", limit: 3).size
  end

  test "dictionary contains common remedies" do
    %w[Belladonna Bryonia Sulphur Phosphorus Lycopodium\ Clavatum Nux\ Vomica
       Arsenicum\ Album Calcarea\ Carbonica Sepia\ Officinalis Silicea\ Terra
       Pulsatilla\ Nigricans Natrum\ Muriaticum Ignatia\ Amara Lachesis\ Mutus].each do |name|
      assert RemedyDictionary::REMEDIES.include?(name), "Missing: #{name}"
    end
  end
end
