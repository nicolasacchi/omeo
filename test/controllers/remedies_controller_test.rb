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
    remedies(:belladonna).touch

    get remedies_url(sort: "recent")
    assert_response :success

    bella_pos = card_position(response.body, "Belladonna")
    nux_pos = card_position(response.body, "Nux Vomica")
    assert bella_pos && nux_pos
    assert_operator bella_pos, :<, nux_pos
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
    assert_equal 24, response.body.scan('data-search-name=').size

    get remedies_url(page: 2)
    assert_response :success
    assert_equal 3, response.body.scan('data-search-name=').size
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
end
