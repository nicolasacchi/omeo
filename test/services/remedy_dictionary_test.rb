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

  test "longest-prefix match keeps the most specific compound name when a potency is appended" do
    # The leading word(s) collide with a SHORTER dictionary entry; the longest
    # (most specific) prefix must win, otherwise OCR'd "Sulphur Iodatum 30CH"
    # would pool its granules into the wrong "Sulphur" remedy.
    assert_equal "Sulphur Iodatum", RemedyDictionary.find_match("Sulphur Iodatum 30CH")
    assert_equal "Solidago Virgaurea", RemedyDictionary.find_match("Solidago Virgaurea 6CH")
    assert_equal "Alumina Silicata", RemedyDictionary.find_match("Alumina Silicata 200")
    assert_equal "Tuberculinum Bovinum", RemedyDictionary.find_match("Tuberculinum Bovinum 1M")
  end

  test "longest-prefix match still strips a trailing potency from a simple name" do
    assert_equal "Belladonna", RemedyDictionary.find_match("Belladonna 30CH")
    assert_equal "Sulphur", RemedyDictionary.find_match("Sulphur 30CH")
  end

  test "dictionary contains common remedies" do
    %w[Belladonna Bryonia Sulphur Phosphorus Lycopodium\ Clavatum Nux\ Vomica
       Arsenicum\ Album Calcarea\ Carbonica Sepia\ Officinalis Silicea\ Terra
       Pulsatilla\ Nigricans Natrum\ Muriaticum Ignatia\ Amara Lachesis\ Mutus].each do |name|
      assert RemedyDictionary::REMEDIES.include?(name), "Missing: #{name}"
    end
  end
end
