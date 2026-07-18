require "test_helper"

# Asserts every English (source) translation key defined in this app's own
# config/locales/*.yml files also has an Italian counterpart, and vice versa.
#
# Missing :it keys are NOT fatal at runtime -- config.i18n.fallbacks = true
# (config/application.rb) makes a missing :it key safely fall back to :en --
# but full parity is the goal of the Italian localization work, so this is a
# hard assertion: a red run here means an en key that still needs an Italian
# translation (or an it key that's a typo / no longer has an en source).
#
# Deliberately does NOT use I18n.backend.send(:translations) -- that also
# includes the locale files bundled inside gems (Rails, Devise's own
# defaults, ...), which only ship English and are outside this app's control
# to translate; comparing against those would never reach "parity".
class I18nParityTest < ActiveSupport::TestCase
  LOCALE_DIR = Rails.root.join("config/locales")

  test "every en.* key has an it.* counterpart" do
    missing_in_it = flatten_keys(locale_tree("en")) - flatten_keys(locale_tree("it"))

    assert_empty missing_in_it.sort,
      "Italian translation is missing #{missing_in_it.size} key(s) present in English:\n" +
        missing_in_it.sort.join("\n")
  end

  test "it.* does not define keys absent from en.* (typo / stale-key guard)" do
    extra_in_it = flatten_keys(locale_tree("it")) - flatten_keys(locale_tree("en"))

    assert_empty extra_in_it.sort,
      "Italian translation defines #{extra_in_it.size} key(s) with no English source " \
      "(likely a typo, or the en key needs adding first):\n" + extra_in_it.sort.join("\n")
  end

  private

  # Deep-merges the `en:`/`it:` root of every config/locales/*.yml file into
  # one tree, mirroring how I18n itself merges the many topic files (see
  # config/application.rb comment on the default `**/*.{rb,yml}` load path).
  def locale_tree(locale)
    Dir.glob(LOCALE_DIR.join("*.yml")).sort.each_with_object({}) do |path, tree|
      root = (YAML.load_file(path) || {})[locale.to_s]
      tree.deep_merge!(root) if root.is_a?(Hash)
    end
  end

  def flatten_keys(hash, prefix = nil)
    hash.each_with_object([]) do |(key, value), keys|
      full_key = prefix ? "#{prefix}.#{key}" : key.to_s
      if value.is_a?(Hash)
        keys.concat(flatten_keys(value, full_key))
      else
        keys << full_key
      end
    end
  end
end
