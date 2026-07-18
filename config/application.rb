require_relative "boot"

require "rails/all"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Remedium
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # The app and its users are in Italy; medication reminders are entered as
    # local wall-clock times ("08:00") and must fire at that local time.
    # ActiveRecord still stores all timestamps in UTC (Rails default).
    config.time_zone = ENV.fetch("APP_TIME_ZONE", "Europe/Rome")
    # config.eager_load_paths << Rails.root.join("extras")

    # The app targets Italian homeopathy users; English is the source/default
    # locale (raise_on_missing_translations in dev/test is keyed off it), and
    # Italian is the second supported locale (per-user, see
    # ApplicationController#switch_locale + User#locale). Rails' default I18n
    # load path already globs `config/locales/**/*.{rb,yml}`, so every
    # `config/locales/*.en.yml` / `*.it.yml` topic file here (plus nested
    # dirs, should any be added later) loads automatically -- no load_path
    # change needed.
    config.i18n.available_locales = [ :en, :it ]
    config.i18n.default_locale = :en
    # A missing :it key falls back to :en instead of raising, so partial
    # Italian coverage is safe and the (locale: :en) test suite is unaffected.
    config.i18n.fallbacks = true
  end
end
