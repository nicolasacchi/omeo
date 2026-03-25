require "test_helper"

class RemedyDictionaryTest < ActiveSupport::TestCase
  test "exact match case-insensitive" do
    assert_equal "Belladonna", RemedyDictionary.find_match("Belladonna")
    assert_equal "Belladonna", RemedyDictionary.find_match("belladonna")
    assert_equal "Belladonna", RemedyDictionary.find_match("BELLADONNA")
  end

  test "partial name matches to full name" do
    assert_equal "Arnica Montana", RemedyDictionary.find_match("Arnica")
    assert_equal "Nux Vomica", RemedyDictionary.find_match("Nux Vomica")
  end

  test "close misspelling matches via edit distance" do
    assert_equal "Belladonna", RemedyDictionary.find_match("Belladona")
    assert_equal "Stramonium", RemedyDictionary.find_match("Stramoniu")
    assert_equal "Sulphur", RemedyDictionary.find_match("Sulfur")
  end

  test "returns nil for no match" do
    assert_nil RemedyDictionary.find_match("NotARemedy")
    assert_nil RemedyDictionary.find_match("")
    assert_nil RemedyDictionary.find_match(nil)
  end

  test "dictionary contains common remedies" do
    %w[Belladonna Bryonia Sulphur Phosphorus Lycopodium\ Clavatum Nux\ Vomica
       Arsenicum\ Album Calcarea\ Carbonica Sepia\ Officinalis Silicea\ Terra
       Pulsatilla\ Nigricans Natrum\ Muriaticum Ignatia\ Amara Lachesis\ Mutus].each do |name|
      assert RemedyDictionary::REMEDIES.include?(name), "Missing: #{name}"
    end
  end
end
