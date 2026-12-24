require "test_helper"

module Telegram
  class StockLookupTest < ActiveSupport::TestCase
    setup do
      # Belladonna 30CH (65/80) and Nux Vomica 200K (12/80).
      @family = families(:rossi)
    end

    test "a name, a part of it and a dilution find the same remedy" do
      [ "Belladonna", "bella", "belladonna 30ch", "30 CH bella" ].each do |text|
        assert_equal "Belladonna 30CH: 65/80 granules (81%)", lookup(text), text
      end
    end

    test "a misspelt or abbreviated name finds its remedy, but only in the dilution asked for" do
      add("Sulphur", "9")
      add("Belladonna", "200")

      assert_match(/\ASulphur 9CH:/, lookup("sulfur"))
      assert_equal [ "Belladonna 30CH" ], found_in(lookup("belladona 30ch"))
      assert_equal [ "Belladonna 200CH", "Belladonna 30CH" ], found_in(lookup("belladona")).sort
      assert_match(/\ANux Vomica 200K:/, lookup("nux-v. 200 k"))
    end

    test "a low remedy is marked" do
      assert_equal "Nux Vomica 200K: 12/80 granules (15%) ⚠️ low", lookup("nux vom")
    end

    test "a few results also say where the remedy is and when it expires, in the user's language" do
      remedies(:belladonna).update!(location: "Kitchen", expires_on: Date.new(2020, 3, 1))

      assert_equal "Belladonna 30CH: 65/80 granules (81%)\n📍 Kitchen\n⚠️ Expired on 2020-03-01", lookup("bella")
      assert_equal "Belladonna 30CH: 65/80 granuli (81%)\n📍 Kitchen\n⚠️ Scaduto il 01/03/2020", lookup("bella", locale: "it")
    end

    test "many results are one line each, up to a limit" do
      33.times { |i| add("Testum #{i.to_s.rjust(2, "0")}", "9", location: "Shelf") }

      *lines, last = lookup("testum").lines(chomp: true)
      assert_equal 30, lines.size
      assert lines.all? { |line| line.match?(/\ATestum \d\d 9CH: /) }
      assert_match(/\A…and 3 more/, last)
    end

    test "without a match the answer names what is close in the family's stock, and where to make changes" do
      assert_match(/matches "belladonna 200k"\.\nSimilar in your inventory: Belladonna 30CH\.\n.*ask your agent/, lookup("belladonna 200k"))
      assert_match(/Similar in your inventory: Belladonna\./, lookup("quanta beladona ho?"))
      assert_match(/ask your agent/, lookup("xyzzy"))
      assert_no_match(/Similar/, lookup("xyzzy"))
    end

    test "remedies of another family never show up" do
      [ "arnica montana 9ch", "arnica", "arnika", "quanta arnica ho?" ].each do |text|
        assert_no_match(/Arnica Montana|80/, lookup(text), text)
      end
    end

    test "what comes from the data or the chat is escaped" do
      add("Testum <b>& Co", "9", location: "<shelf>")

      assert_match(/\ATestum &lt;b&gt;&amp; Co 9CH: .*\n📍 &lt;shelf&gt;\z/, lookup("testum"))
      assert_match(/Similar in your inventory: Testum &lt;b&gt;&amp; Co\./, lookup("testun"))
      assert_match(/"&lt;i&gt;xyzzy"/, lookup("<i>xyzzy"))
    end

    test "LIKE wildcards and control characters are no wildcards" do
      assert_match(/Nothing in your inventory/, lookup("%"))
      assert_match(/\ABelladonna 30CH:/, lookup("\u0000bella\u202E\n30ch"))
    end

    test "only the beginning of an overlong text is used" do
      assert_operator lookup("y" * 4000).length, :<, 400
    end

    test "an empty inventory gets its own sentence" do
      assert_match(/inventory is empty/, StockLookup.new(Family.create!(name: "New"), "bella", locale: "en").answer)
    end

    private

    def lookup(text, locale: "en") = StockLookup.new(@family, text, locale: locale).answer

    def found_in(answer) = answer.lines.map { |line| line[/\A[^:]+/] }

    def add(name, potency, **attributes)
      @family.remedies.create!(name: name, potency: potency, scale: "CH", total_granules: 80, remaining_granules: 80, **attributes)
    end
  end
end
