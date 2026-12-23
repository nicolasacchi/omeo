require "test_helper"

class RestocksControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    sign_in users(:marco)
    @low = remedies(:nux_vomica) # 12/80, below rossi's 20% threshold
    @stocked = remedies(:belladonna) # 65/80
  end

  def listed?(remedy)
    get shopping_list_url
    assert_response :success
    css_select("#restock_remedy_#{remedy.id}").any?
  end

  test "index requires sign in" do
    sign_out users(:marco)
    get shopping_list_url
    assert_redirected_to new_user_session_url
  end

  test "index lists low and requested remedies with the reason, by name" do
    @stocked.update!(restock_requested_at: Time.current)

    get shopping_list_url

    assert_response :success
    assert_equal [ "restock_remedy_#{@stocked.id}", "restock_remedy_#{@low.id}" ], css_select("main li").map { |li| li["id"] }
    assert_select "#restock_remedy_#{@low.id}" do
      assert_select "span", text: "Low stock"
      assert_select "span", text: "Requested", count: 0
      assert_select "button", text: "Remove", count: 0
      assert_select "input[name=granules][value='80']"
    end
    assert_select "#restock_remedy_#{@stocked.id}" do
      assert_select "span", text: "Requested"
      assert_select "span", text: "Low stock", count: 0
      assert_select "button", text: "Remove"
    end
  end

  test "index suggests the tube size of the remedy's first brand" do
    BrandDefault.create!(brand: "Cemon Dynamis", tube_type: "granules", estimated_granules: 140)

    get shopping_list_url

    assert_select "#restock_remedy_#{@low.id} input[name=granules][value='140']"
  end

  test "index never shows another family's remedies" do
    remedies(:bianchi_arnica).update!(restock_requested_at: Time.current)
    refute listed?(remedies(:bianchi_arnica))
  end

  test "index shows the empty state when nothing needs buying" do
    @low.update!(remaining_granules: 80)
    get shopping_list_url
    assert_response :success
    assert_match I18n.t("restocks.index.empty_title"), response.body
  end

  test "create puts a well stocked remedy on the list" do
    refute listed?(@stocked)

    post remedy_restock_url(@stocked)

    assert_redirected_to remedy_path(@stocked)
    assert_match "Belladonna 30CH", flash[:notice]
    assert listed?(@stocked)
  end

  test "destroy takes a requested remedy off the list" do
    @stocked.update!(restock_requested_at: Time.current)

    delete remedy_restock_url(@stocked), headers: { "Referer" => shopping_list_url }

    assert_redirected_to shopping_list_url
    refute listed?(@stocked)
  end

  test "destroy on a remedy that is also low says it stays listed" do
    @low.update!(restock_requested_at: Time.current)

    delete remedy_restock_url(@low)

    assert_nil @low.reload.restock_requested_at
    assert_equal I18n.t("flash.restocks.request_cleared_still_low", name: @low.display_name), flash[:notice]
    assert listed?(@low)
  end

  test "buying a tube raises stock and capacity, logs it and leaves the list" do
    @low.update!(restock_requested_at: Time.current, last_low_stock_alert_at: 1.hour.ago)

    assert_difference -> { @low.inventory_adjustments.restock.count }, 1 do
      patch remedy_restock_url(@low), params: { granules: "80" }
    end

    assert_redirected_to shopping_list_url
    @low.reload
    assert_equal 92, @low.remaining_granules
    assert_equal 160, @low.total_granules
    assert_nil @low.restock_requested_at
    assert_nil @low.last_low_stock_alert_at, "recovery must re-arm the low stock alert"
    refute listed?(@low)
  end

  test "a purchase too small to recover keeps the remedy listed as low" do
    families(:rossi).update!(low_stock_threshold_percent: 60)
    patch remedy_restock_url(@low), params: { granules: "80" } # 92 of 160
    assert_equal 92, @low.reload.remaining_granules
    assert listed?(@low)
  end

  test "quantities outside 1..2000 or not whole numbers are rejected" do
    [ nil, "", "0", "-5", "2001", "12.5", "80 tubes" ].each do |granules|
      assert_no_difference -> { InventoryAdjustment.count } do
        patch remedy_restock_url(@low), params: { granules: granules }
      end
      assert_redirected_to shopping_list_url
      assert flash[:alert].present?, "expected an alert for #{granules.inspect}"
      assert_equal [ 12, 80 ], [ @low.reload.remaining_granules, @low.total_granules ]
    end
  end

  test "the largest allowed quantity is accepted" do
    patch remedy_restock_url(@low), params: { granules: "2000" }
    assert_equal 2012, @low.reload.remaining_granules
  end

  test "every member action 404s on another family's remedy" do
    foreign = remedies(:bianchi_arnica)
    get shopping_list_url # a 404 raised on the very first request would drop the test sign-in

    post remedy_restock_url(foreign)
    assert_response :not_found
    assert_nil foreign.reload.restock_requested_at

    patch remedy_restock_url(foreign), params: { granules: "80" }
    assert_response :not_found
    assert_equal 80, foreign.reload.total_granules

    foreign.update!(restock_requested_at: Time.current)
    delete remedy_restock_url(foreign)
    assert_response :not_found
    assert foreign.reload.restock_requested_at
  end

  test "list and notices render in Italian" do
    users(:marco).update!(locale: "it")
    get shopping_list_url
    assert_response :success
    assert_select "h1", text: "Lista della spesa"
    assert_select "button", text: "Comprato"
    assert_select "nav a", text: "Lista della spesa", count: 2

    patch remedy_restock_url(@low), params: { granules: "80" }
    assert_equal "80 granuli aggiunti a Nux Vomica 200K.", flash[:notice]
  end
end
