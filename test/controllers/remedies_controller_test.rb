require "test_helper"

class RemediesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "index shows only family remedies" do
    sign_in users(:marco)
    get remedies_url
    assert_response :success
    assert_match "Belladonna", response.body
    assert_no_match "Arnica Montana", response.body  # belongs to bianchi family
  end

  test "unauthenticated user redirected to sign in" do
    get remedies_url
    assert_response :redirect
  end

  test "user without family redirected to setup" do
    user = User.create!(email: "new@test.com", password: "password123")
    sign_in user
    get remedies_url
    assert_redirected_to setup_path
  end

  # The card grid renders each remedy's bare name inside an <h3>; matching on
  # that (rather than a plain substring) avoids false positives from the
  # low-stock banner, which also mentions remedy names (as "Name PotencyScale")
  # above the grid regardless of sort order.
  def card_position(body, name)
    body.index(">#{name}</h3>")
  end

  test "index sorts by fill ascending when sort=fill" do
    sign_in users(:marco)
    # nux_vomica is 12/80 (15%) remaining; belladonna is 65/80 (81.25%).
    get remedies_url(sort: "fill")
    assert_response :success

    nux_pos = card_position(response.body, "Nux Vomica")
    bella_pos = card_position(response.body, "Belladonna")
    assert nux_pos && bella_pos
    assert_operator nux_pos, :<, bella_pos
  end

  test "index sorts by recently updated when sort=recent" do
    sign_in users(:marco)
    # Nux Vomica sorts after Belladonna by name, so only recency can put it first.
    remedies(:belladonna).update_columns(updated_at: 1.day.ago)
    remedies(:nux_vomica).touch

    get remedies_url(sort: "recent")
    assert_response :success

    bella_pos = card_position(response.body, "Belladonna")
    nux_pos = card_position(response.body, "Nux Vomica")
    assert bella_pos && nux_pos
    assert_operator nux_pos, :<, bella_pos
  end

  test "index ignores unknown sort values and falls back to name order" do
    sign_in users(:marco)
    get remedies_url(sort: "bogus")
    assert_response :success

    bella_pos = card_position(response.body, "Belladonna")
    nux_pos = card_position(response.body, "Nux Vomica")
    assert bella_pos && nux_pos
    assert_operator bella_pos, :<, nux_pos
  end

  test "sort links preserve other query params without duplicating sort" do
    sign_in users(:marco)
    get remedies_url(sort: "fill", q: "bell")
    assert_response :success

    hrefs = response.body.scan(/href="(\/inventory\?[^"]*)"/).flatten
    assert hrefs.any?
    hrefs.each do |href|
      assert_operator href.scan("sort=").size, :<=, 1, "sort param duplicated in #{href}"
      assert_includes href, "q=bell"
    end
  end

  test "index paginates results and page 2 shows the remainder" do
    sign_in users(:marco)
    family = families(:rossi)
    25.times do |i|
      Remedy.create!(family: family, name: format("Extra Remedy %02d", i), potency: "6", scale: "CH",
                      total_granules: 80, remaining_granules: 80)
    end
    # 2 fixtures (rossi) + 25 new = 27 total for this family.

    get remedies_url
    assert_response :success
    assert_equal 24, response.body.scan("data-search-name=").size

    get remedies_url(page: 2)
    assert_response :success
    assert_equal 3, response.body.scan("data-search-name=").size
  end

  test "pagination does not leak other families' remedies onto later pages" do
    sign_in users(:marco)
    family = families(:rossi)
    25.times do |i|
      Remedy.create!(family: family, name: format("Extra Remedy %02d", i), potency: "6", scale: "CH",
                      total_granules: 80, remaining_granules: 80)
    end

    get remedies_url(page: 2)
    assert_response :success
    assert_no_match "Arnica Montana", response.body  # belongs to bianchi family
  end

  test "new renders the manual-add form" do
    sign_in users(:marco)
    get new_remedy_url
    assert_response :success
  end

  test "create adds a family-scoped remedy, defaulting remaining to total" do
    sign_in users(:marco)
    family = families(:rossi)

    assert_difference -> { family.remedies.count }, 1 do
      post remedies_url, params: {
        remedy: { name: "Pulsatilla", potency: "30", scale: "CH", total_granules: 80, brands: "Boiron" }
      }
    end

    assert_response :redirect
    remedy = family.remedies.find_by(name: "Pulsatilla")
    assert remedy
    assert_equal "30", remedy.potency
    assert_equal "CH", remedy.scale
    assert_equal 80, remedy.total_granules
    assert_equal 80, remedy.remaining_granules
    assert_equal "Boiron", remedy.brands
  end

  test "create rejects a duplicate name/potency/scale within the family" do
    sign_in users(:marco)
    existing = remedies(:belladonna)
    family = families(:rossi)

    assert_no_difference -> { family.remedies.count } do
      post remedies_url, params: {
        remedy: { name: existing.name, potency: existing.potency, scale: existing.scale, total_granules: 50 }
      }
    end

    assert_response :unprocessable_entity
  end

  test "create does not leak a remedy into another family" do
    sign_in users(:marco)
    bianchi = families(:bianchi)

    assert_no_difference -> { bianchi.remedies.count } do
      post remedies_url, params: {
        remedy: { name: "Sepia", potency: "30", scale: "CH", total_granules: 80 }
      }
    end
  end

  test "update can change name, potency, scale and total_granules" do
    sign_in users(:marco)
    remedy = remedies(:belladonna)

    patch remedy_url(remedy), params: {
      remedy: { name: "Belladonna Renamed", potency: "200", scale: "K", total_granules: 100, remaining_granules: 90, brands: remedy.brands }
    }

    assert_response :redirect
    remedy.reload
    assert_equal "Belladonna Renamed", remedy.name
    assert_equal "200", remedy.potency
    assert_equal "K", remedy.scale
    assert_equal 100, remedy.total_granules
    assert_equal 90, remedy.remaining_granules
  end

  test "update still enforces remaining <= total" do
    sign_in users(:marco)
    remedy = remedies(:belladonna) # 65/80

    patch remedy_url(remedy), params: {
      remedy: { total_granules: 50, remaining_granules: 65 }
    }

    assert_response :unprocessable_entity
    remedy.reload
    assert_equal 80, remedy.total_granules
    assert_equal 65, remedy.remaining_granules
  end

  test "update rejects a remedy belonging to another family" do
    sign_in users(:marco)
    foreign = remedies(:bianchi_arnica)
    original = foreign.remaining_granules

    patch remedy_url(foreign), params: { remedy: { remaining_granules: 1 } }

    assert_response :not_found
    assert_equal original, foreign.reload.remaining_granules
  end

  test "index renders an Export CSV link" do
    sign_in users(:marco)
    get remedies_url
    assert_response :success
    assert_match(/inventory\.csv/, response.body)
  end

  test "index.csv exports family inventory as CSV, excluding other families" do
    sign_in users(:marco)
    get remedies_url(format: :csv)

    assert_response :success
    assert_equal "text/csv", response.media_type
    assert_match "Belladonna", response.body
    assert_no_match "Arnica Montana", response.body  # belongs to bianchi family
  end

  test "index.csv header row uses the export column labels" do
    sign_in users(:marco)
    get remedies_url(format: :csv)

    header = response.body.lines.first
    assert_match "Name", header
    assert_match "Remaining Granules", header
    assert_match "Low Stock", header
  end

  test "index.csv includes a data row with the expected columns for a known remedy" do
    sign_in users(:marco)
    get remedies_url(format: :csv)

    row = response.body.lines.find { |line| line.start_with?("Belladonna,") }
    assert row, "expected a CSV row for Belladonna"
    assert_equal "Belladonna,30,CH,65,80,81.3,Boiron,No,,\n", row
  end

  test "index.csv exports location and expiry and honours the location filter" do
    sign_in users(:marco)
    remedies(:belladonna).update!(location: "Kitchen, top shelf", expires_on: Date.new(2030, 1, 31))

    get remedies_url(format: :csv, location: "Kitchen, top shelf")

    lines = response.body.lines
    assert_equal 2, lines.size
    assert lines.first.end_with?("Location,Expires On\n")
    assert lines.last.end_with?(%(,"Kitchen, top shelf",2030-01-31\n))
  end

  test "location filter is offered only once a location is set" do
    sign_in users(:marco)
    remedies(:bianchi_arnica).update!(location: "Luigi's desk")

    get remedies_url
    assert_select "select[name=location]", count: 0

    remedies(:belladonna).update!(location: "Kitchen")
    get remedies_url
    assert_equal [ "", "Kitchen" ], css_select("select[name=location] option").map { |option| option["value"] }
  end

  test "location filter combines with the search query and both survive in links" do
    sign_in users(:marco)
    remedies(:belladonna).update!(location: "Kitchen")
    remedies(:nux_vomica).update!(location: "Kitchen")
    elsewhere = families(:rossi).remedies.create!(name: "Belladonna", potency: "200", scale: "CH",
      total_granules: 80, remaining_granules: 80, location: "Bathroom")

    get remedies_url(location: "Kitchen", q: "bell", sort: "fill")

    assert_response :success
    assert_equal [ "belladonna 30ch" ], css_select("[data-search-name]").map { |card| card["data-search-name"] }
    assert_select "a[href='#{remedy_path(elsewhere)}']", count: 0
    assert_select "input[name=q][value=bell]"
    assert_select "input[type=hidden][name=sort][value=fill]"
    assert_select "select[name=location] option[selected][value=Kitchen]"
    css_select("nav a[href^='/inventory?']").each do |link|
      assert_includes link["href"], "location=Kitchen"
      assert_includes link["href"], "q=bell"
    end
  end

  test "a search without matches says so instead of claiming an empty inventory" do
    sign_in users(:marco)
    get remedies_url(q: "zzz")
    assert_match I18n.t("remedies.index.no_results"), response.body
    assert_no_match I18n.t("remedies.index.empty_title"), response.body
  end

  test "expiry is flagged on index and show: expired, within 60 days, later, none" do
    sign_in users(:marco)
    remedy = remedies(:belladonna)

    [
      [ 1.day.ago, "Expired", "text-red-600" ],
      [ Time.current, "Expiring soon", "text-amber-600" ],
      [ 60.days.from_now, "Expiring soon", "text-amber-600" ],
      [ 61.days.from_now, nil, "text-stone-500" ],
      [ nil, nil, nil ]
    ].each do |time, badge, css_class|
      remedy.update!(expires_on: time&.to_date)

      get remedies_url
      badges = css_select("[data-search-name] span").map(&:text) & [ "Expired", "Expiring soon" ]
      assert_equal [ badge ].compact, badges, "badge for #{time.inspect}"

      get remedy_url(remedy)
      assert_select "#remedy_expiry", count: css_class ? 1 : 0
      assert_select "#remedy_expiry.#{css_class}" if css_class
    end
  end

  test "create and update save location and expiry" do
    sign_in users(:marco)
    post remedies_url, params: {
      remedy: { name: "Pulsatilla", potency: "30", scale: "CH", total_granules: 80, location: " Kitchen  drawer ", expires_on: "2030-05-31" }
    }
    remedy = families(:rossi).remedies.find_by!(name: "Pulsatilla")
    assert_equal [ "Kitchen drawer", Date.new(2030, 5, 31) ], [ remedy.location, remedy.expires_on ]

    patch remedy_url(remedy), params: { remedy: { location: "", expires_on: "" } }
    remedy.reload
    assert_nil remedy.location
    assert_nil remedy.expires_on
  end

  test "forms suggest only the family's own locations" do
    sign_in users(:marco)
    remedies(:belladonna).update!(location: "Kitchen")
    remedies(:nux_vomica).update!(location: "Kitchen")
    remedies(:bianchi_arnica).update!(location: "Bathroom")

    [ new_remedy_url, edit_remedy_url(remedies(:belladonna)) ].each do |url|
      get url
      assert_response :success
      assert_equal [ "Kitchen" ], css_select("datalist option").map { |option| option["value"] }
    end
  end

  test "show offers to add a remedy to the shopping list, or to take a requested one off" do
    sign_in users(:marco)
    remedy = remedies(:belladonna)

    get remedy_url(remedy)
    assert_select "form[action='#{remedy_restock_path(remedy)}'] button", text: "Add to shopping list"

    remedy.update!(restock_requested_at: Time.current)
    get remedy_url(remedy)
    assert_select "form[action='#{remedy_restock_path(remedy)}'] button", text: "Remove from shopping list"
  end

  test "inventory pages render in Italian" do
    users(:marco).update!(locale: "it")
    sign_in users(:marco)
    remedy = remedies(:belladonna)
    remedy.update!(location: "Cucina", expires_on: Date.new(2020, 3, 5))

    get remedies_url
    assert_select "span", text: "Scaduto"
    assert_select "option", text: "Tutte le posizioni"

    get remedy_url(remedy)
    assert_select "#remedy_expiry", text: "Scaduto il 05/03/2020"

    get new_remedy_adjustment_url(remedy)
    assert_select "option[value=lost_tube]", text: "Tubo perso"
  end

  test "index.csv sets an attachment filename with today's date" do
    sign_in users(:marco)
    get remedies_url(format: :csv)

    assert_match(/attachment/, response.headers["Content-Disposition"])
    assert_match(/remedium-inventory-\d{4}-\d{2}-\d{2}\.csv/, response.headers["Content-Disposition"])
  end

  test "index.csv is not limited by the html per-page pagination" do
    sign_in users(:marco)
    family = families(:rossi)
    25.times do |i|
      Remedy.create!(family: family, name: format("Extra Remedy %02d", i), potency: "6", scale: "CH",
                      total_granules: 80, remaining_granules: 80)
    end
    # 2 fixtures (rossi) + 25 new = 27 total for this family -- more than the
    # 24-per-page html limit, and the CSV must still include all of them.

    get remedies_url(format: :csv)
    assert_response :success

    data_rows = response.body.lines.drop(1)
    assert_equal 27, data_rows.size
  end
end
