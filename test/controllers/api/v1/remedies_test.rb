require "test_helper"
require "api_test_helper"

class Api::V1::RemediesTest < ActionDispatch::IntegrationTest
  include ApiTestHelper

  setup do
    @belladonna = remedies(:belladonna)
    @nux = remedies(:nux_vomica)
    @foreign = remedies(:bianchi_arnica)
  end

  # --- list ---

  test "lists the family's remedies by name with pagination" do
    api :get, "/remedies", params: { per_page: 1 }

    assert_response :success
    assert_equal [ "Belladonna" ], names
    assert_equal({ "page" => 1, "per_page" => 1, "pages" => 2, "total" => 2 }, response.parsed_body["meta"])
  end

  test "q matches words against name, potency and scale" do
    assert_filter({ q: "30ch bella" }, @belladonna)
    assert_filter({ q: "arnica" })
  end

  test "name is exact, ignores case and accepts abbreviations and variants" do
    assert_filter({ name: "BELLADONNA" }, @belladonna)
    assert_filter({ name: "Bell." }, @belladonna)
    assert_filter({ name: "nux-v." }, @nux)
    assert_filter({ name: "Nux Moschata" })
  end

  test "name finds a remedy stored under a name the dictionary would rewrite" do
    @nux.update!(name: "Bell")
    assert_filter({ name: "bell" }, @nux, @belladonna)
  end

  test "potency and scale are exact and ignore case" do
    @nux.update!(potency: "MK")
    assert_filter({ potency: "mk" }, @nux)
    assert_filter({ potency: "1M", scale: "k" }, @nux)
    assert_filter({ potency: "3" })
    assert_filter({ scale: "ch" }, @belladonna)
  end

  test "location is exact" do
    @nux.update!(location: "Travel kit")
    assert_filter({ location: "Travel kit" }, @nux)
    assert_filter({ location: "Travel" })
  end

  test "low_stock and to_restock" do
    assert_filter({ low_stock: true }, @nux)
    assert_filter({ low_stock: false }, @belladonna, @nux)

    @belladonna.update!(restock_requested_at: Time.current)
    assert_filter({ to_restock: true }, @belladonna, @nux)
  end

  test "expiring_days includes what has already expired" do
    @belladonna.update!(expires_on: 40.days.from_now.to_date)
    @nux.update!(expires_on: 5.days.ago.to_date)

    assert_filter({ expiring_days: 60 }, @belladonna, @nux)
    assert_filter({ expiring_days: 30 }, @nux)
  end

  test "filters combine" do
    @belladonna.update!(restock_requested_at: Time.current, location: "Kitchen")
    @nux.update!(location: "Kitchen")

    assert_filter({ to_restock: true, location: "Kitchen" }, @belladonna, @nux)
    assert_filter({ to_restock: true, scale: "CH" }, @belladonna)
    assert_filter({ low_stock: true, name: "Belladonna" })
  end

  test "sort orders" do
    @belladonna.update_columns(updated_at: 1.day.ago)
    @nux.update_columns(updated_at: 1.hour.ago)
    { "name" => %w[Belladonna Nux\ Vomica], "fill" => %w[Nux\ Vomica Belladonna], "recent" => %w[Nux\ Vomica Belladonna] }.each do |sort, expected|
      api :get, "/remedies", params: { sort: sort }
      assert_equal expected, names, sort
    end
  end

  test "refuses unusable filter values" do
    { low_stock: "maybe", to_restock: "yes", expiring_days: "soon", sort: "price" }.each do |filter, value|
      api :get, "/remedies", params: { filter => value }
      assert_invalid filter
    end
    api :get, "/remedies", params: { expiring_days: -1 }
    assert_invalid :expiring_days
  end

  test "listing more remedies takes no more queries" do
    api :get, "/remedies"
    before = count_queries { api :get, "/remedies" }
    5.times do |i|
      remedy = families(:rossi).remedies.create!(name: "Sulphur", potency: i.to_s, scale: "CH", total_granules: 80, remaining_granules: 80)
      Prescription.prescribe!(
        family: remedy.family, user: users(:marco), remedy: remedy, granules_per_dose: 3, doses_per_day: 3, days: 3
      ).sole.log_dose!(status: :taken, user: users(:marco), source: :web)
    end

    assert_equal before, count_queries { api :get, "/remedies" }
    assert_equal 7, data.size
  end

  # --- read ---

  test "shows a remedy" do
    @belladonna.update!(brands: "Boiron, Cemon", expires_on: "2020-01-31", location: "Drawer")
    api :get, "/remedies/#{@belladonna.id}"

    assert_response :success
    assert_equal({
      "id" => @belladonna.id, "name" => "Belladonna", "potency" => "30", "scale" => "CH", "display_name" => "Belladonna 30CH",
      "remaining_granules" => 65, "total_granules" => 80, "booked_granules" => 0, "fill_percent" => 81.3, "low_stock" => false,
      "brands" => [ "Boiron", "Cemon" ], "location" => "Drawer", "expires_on" => "2020-01-31", "expired" => true,
      "restock_requested" => false, "created_at" => @belladonna.created_at.iso8601, "updated_at" => @belladonna.updated_at.iso8601
    }, data)
  end

  test "another family's remedy is not found" do
    [ [ :get, nil ], [ :patch, { name: "Sulphur" } ], [ :delete, nil ], [ :post, nil, "/finish" ] ].each do |method, params, action|
      api method, "/remedies/#{@foreign.id}#{action}", params: params
      assert_response :not_found
      assert_equal "not_found", error["code"]
    end
    assert_equal [ "Arnica Montana", 80 ], @foreign.reload.values_at(:name, :total_granules)
  end

  # --- create ---

  test "creates a full remedy and normalizes its identity" do
    api :post, "/remedies", params: { name: "Arn.", potency: " 200 ", scale: "k", total_granules: 80,
      brands: [ "Boiron", " Cemon ", "boiron" ], location: "Drawer", expires_on: "2030-06-30" }

    assert_response :created
    assert_equal "Arnica Montana 200K", data["display_name"]
    assert_equal [ 80, 80 ], data.values_at("remaining_granules", "total_granules")
    assert_equal [ "Boiron", "Cemon" ], data["brands"]
    assert_equal [ "Drawer", "2030-06-30" ], data.values_at("location", "expires_on")
    assert_equal families(:rossi), Remedy.find(data["id"]).family
  end

  test "creates a partly used remedy" do
    create_sulphur remaining_granules: 0
    assert_response :created
    assert_equal 0, data["remaining_granules"]
  end

  test "create finds the remedy already there when the label writes its dilution differently" do
    @nux.update!(potency: "MK")
    create_sulphur name: "Nux Vomica", potency: "1M", scale: "K"
    assert_conflict_with @nux
  end

  test "create requires name, potency, scale and total_granules" do
    %i[name potency scale total_granules].each do |field|
      api :post, "/remedies", params: sulphur.except(field)
      assert_response :bad_request
      assert_equal "parameter_missing", error["code"]
    end
  end

  test "create refuses unusable values, naming the field" do
    {
      name: [ nil, "  ", [ "Sulphur" ] ],
      potency: [ nil, "" ],
      scale: [ nil, "C", "ZZ" ],
      total_granules: [ nil, "abc", -1, 1.5, true, 10**30 ],
      remaining_granules: [ "abc", -1, 81 ],
      brands: [ "Boiron", [ "Boiron, Cemon" ], [ "" ], [ 3 ] ],
      location: [ 5, "x" * 81 ],
      expires_on: [ "soon", "2027-02-30", "2027-1-1", "", 2027 ]
    }.each do |field, values|
      values.each do |value|
        assert_no_difference("Remedy.count", "#{field}: #{value.inspect}") { create_sulphur(field => value) }
        assert_invalid field
      end
    end
  end

  test "create reports every unusable value at once" do
    create_sulphur scale: "ZZ", total_granules: "abc"
    assert_equal %w[scale total_granules], error["details"].keys.sort
  end

  test "create answers a conflict with the existing remedy" do
    create_sulphur name: "bell.", potency: 30
    assert_conflict_with @belladonna
  end

  test "the same remedy in another family is no conflict" do
    create_sulphur name: "Arnica Montana", potency: "9"
    assert_response :created
  end

  test "a creation or rename that loses the race on the unique index is a conflict too" do
    without_uniqueness_validation do
      create_sulphur name: "Belladonna"
      assert_conflict_with @belladonna

      api :patch, "/remedies/#{@nux.id}", params: { name: "Belladonna", potency: "30", scale: "CH" }
      assert_conflict_with @belladonna
    end
  end

  # --- update ---

  test "updates only the given fields" do
    @belladonna.update!(location: "Drawer")
    api :patch, "/remedies/#{@belladonna.id}", params: { brands: [ "Cemon", "Unda" ], expires_on: "2030-01-31", total_granules: 160 }

    assert_response :success
    assert_equal [ "Cemon", "Unda" ], data["brands"]
    assert_equal [ "Belladonna 30CH", 65, 160, "Drawer", "2030-01-31" ],
      data.values_at("display_name", "remaining_granules", "total_granules", "location", "expires_on")
  end

  test "null clears the optional fields" do
    @belladonna.update!(location: "Drawer", expires_on: "2030-01-31")
    api :patch, "/remedies/#{@belladonna.id}", params: { brands: nil, location: nil, expires_on: nil }

    assert_response :success
    assert_equal [ [], nil, nil ], data.values_at("brands", "location", "expires_on")
  end

  test "null is refused on required fields" do
    %i[name potency scale total_granules remaining_granules].each do |field|
      api :patch, "/remedies/#{@belladonna.id}", params: { field => nil }
      assert_invalid field
    end
  end

  test "stock above capacity is refused" do
    [ { remaining_granules: 81 }, { total_granules: 64 } ].each do |params|
      api :patch, "/remedies/#{@belladonna.id}", params: params
      assert_invalid :remaining_granules
    end
    assert_equal [ 65, 80 ], @belladonna.reload.values_at(:remaining_granules, :total_granules)
  end

  test "an unusual stored scale survives an update that leaves it alone" do
    @belladonna.update_columns(scale: "C")
    api :patch, "/remedies/#{@belladonna.id}", params: { location: "Drawer" }
    assert_response :success
    assert_equal "C", data["scale"]

    api :patch, "/remedies/#{@belladonna.id}", params: { scale: "Q" }
    assert_invalid :scale
  end

  test "renaming onto another remedy is a conflict" do
    api :patch, "/remedies/#{@nux.id}", params: { name: "Bell.", potency: "30", scale: "ch" }
    assert_conflict_with @belladonna
    assert_equal "Nux Vomica", @nux.reload.name
  end

  # --- finish ---

  test "finishes a remedy whose last tube is empty" do
    @nux.update!(restock_requested_at: Time.current)
    api :post, "/remedies/#{@nux.id}/finish"

    assert_response :success
    assert_equal [ @nux.id, 0, 0, false, false ],
      data.values_at("id", "remaining_granules", "total_granules", "low_stock", "restock_requested")
    assert_equal users(:marco), @nux.inventory_adjustments.finished.sole.user

    assert_filter({ to_restock: true })
    assert_filter({}, @belladonna, @nux)
  end

  test "a remedy with a running course cannot be finished" do
    api :post, "/remedies/#{@belladonna.id}/finish"

    assert_response :conflict
    assert_equal "in_use", error["code"]
    assert_match(/Belladonna 30CH has a running course: cancel it first/, error["message"])
    assert_equal({ "prescription_ids" => [ prescriptions(:active_belladonna).id ] }, error["details"])
    assert_equal [ 65, 80 ], @belladonna.reload.values_at(:remaining_granules, :total_granules)
  end

  test "a read-only token cannot finish a remedy" do
    api :post, "/remedies/#{@nux.id}/finish", token: api_token(access: :read)
    assert_response :forbidden
    assert_equal 12, @nux.reload.remaining_granules
  end

  # --- delete ---

  test "deletes a remedy without history" do
    create_sulphur
    id = data["id"]
    api :delete, "/remedies/#{id}"

    assert_response :success
    assert_equal({ "deleted" => true }, data)
    assert_not Remedy.exists?(id)
  end

  test "a remedy with prescriptions or adjustments cannot be deleted" do
    adjusted = families(:rossi).remedies.create!(name: "Sulphur", potency: "9", scale: "CH", total_granules: 80, remaining_granules: 80)
    adjusted.adjust_stock!(new_granules: 70, adjustment_type: "recount", user: users(:marco))

    [ @nux, adjusted ].each do |remedy|
      api :delete, "/remedies/#{remedy.id}"
      assert_response :conflict
      assert_equal "in_use", error["code"]
      assert_includes error["message"], "POST /remedies/#{remedy.id}/finish"
      assert Remedy.exists?(remedy.id)
    end
  end

  private

  def names = data.map { |remedy| remedy["name"] }

  def sulphur = { name: "Sulphur", potency: "30", scale: "CH", total_granules: 80 }

  def create_sulphur(**overrides)
    api :post, "/remedies", params: sulphur.merge(overrides)
  end

  def assert_filter(params, *expected)
    api :get, "/remedies", params: params
    assert_response :success
    assert_equal expected.map(&:id).sort, data.map { |remedy| remedy["id"] }.sort, params.inspect
  end

  def assert_invalid(field)
    assert_response :unprocessable_entity
    assert_equal "validation_failed", error["code"]
    assert_includes error["details"].keys, field.to_s
  end

  def assert_conflict_with(remedy)
    assert_response :conflict
    assert_equal "already_exists", error["code"]
    assert_equal({ "id" => [ remedy.id ] }, error["details"])
  end

  def count_queries(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name].in?([ "SCHEMA", "TRANSACTION" ]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end

  # What a concurrent request sees between its uniqueness check and its write.
  def without_uniqueness_validation
    validator = Remedy.validators.grep(ActiveRecord::Validations::UniquenessValidator).first
    validator.define_singleton_method(:validate_each) { |*| }
    yield
  ensure
    validator.singleton_class.remove_method(:validate_each)
  end
end
