require "test_helper"

class ScanItemTest < ActiveSupport::TestCase
  test "auto_fill_granules! uses the granules default for granules tubes" do
    item = scan_items(:item_one)
    item.estimated_granules = nil
    item.tube_type = "granules"
    item.auto_fill_granules!
    assert_equal 80, item.estimated_granules
  end

  test "auto_fill_granules! uses the globuli estimate (~200) for globuli tubes" do
    item = scan_items(:item_one) # brand Boiron
    item.estimated_granules = nil
    item.tube_type = "globuli"
    item.auto_fill_granules!
    assert_equal 200, item.estimated_granules
  end

  test "auto_fill_granules! treats a blank tube_type as granules" do
    item = scan_items(:item_one)
    item.estimated_granules = nil
    item.tube_type = nil
    item.auto_fill_granules!
    assert_equal 80, item.estimated_granules
  end

  test "a tube without potency, scale or a readable name is always unclear" do
    item = scan_items(:item_one)
    { potency: " ", scale: nil, remedy_name: "?" }.each do |field, value|
      original = item[field]
      item.update!(field => value)
      assert item.reload.unclear?, field.to_s

      item.update!(field => original)
      refute item.reload.unclear?, "completing #{field} must clear the flag"
    end

    item.update!(potency: nil, unclear: false)
    assert item.reload.unclear?
  end

  test "filling in only a part keeps the tube unclear" do
    item = unclear_item(remedy_name: "?")
    item.update!(potency: "30")
    assert item.reload.unclear?
    item.update!(scale: "CH")
    assert item.reload.unclear?, "the name is still missing"
    item.update!(remedy_name: "Sulphur")
    refute item.reload.unclear?
  end

  test "an explicit unclear wins over completing the tube" do
    item = unclear_item
    item.update!(potency: "30", scale: "CH", unclear: true)
    assert item.reload.unclear?

    item.update!(brand: "Boiron")
    assert item.reload.unclear?, "a complete tube stays unclear until someone says otherwise"
  end

  test "correct! completes an unclear tube and only then normalizes its name" do
    item = unclear_item(remedy_name: "Belladona")
    item.correct!("scale" => "ch")
    assert_equal [ "Belladona", nil, "CH", true ], item.reload.values_at(:remedy_name, :potency, :scale, :unclear)

    item.correct!("potency" => "30")
    assert_equal [ "Belladonna", "30", "CH", false ], item.reload.values_at(:remedy_name, :potency, :scale, :unclear)
  end

  test "correct! with a blank potency makes a clear tube unclear" do
    item = scan_items(:item_one)
    item.correct!("potency" => "", "note" => " sticker over the number ")
    assert_equal [ nil, "CH", true, "sticker over the number" ], item.reload.values_at(:potency, :scale, :unclear, :note)
  end

  test "identify! merges a tube of a confirmed scan only once, even on concurrent calls" do
    item = unclear_item(remedy_name: "Sulphur")
    item.scan_session.update!(status: :confirmed)
    racer = ScanItem.find(item.id)

    remedy = item.identify!({ "potency" => "30CH", "estimated_granules" => 40 }, user: users(:marco))
    assert_equal [ "Sulphur 30CH", 40 ], [ remedy.display_name, remedy.remaining_granules ]
    refute item.reload.unclear?
    assert item.corrected?

    assert racer.unclear?, "racer's copy is intentionally stale to simulate the race"
    assert_raises(ScanItem::NotUnclear) { racer.identify!({ "potency" => "30CH" }, user: users(:marco)) }
    assert_equal 40, remedy.reload.remaining_granules
  end

  test "identify! that is still incomplete changes nothing and can be repeated" do
    item = unclear_item
    item.scan_session.update!(status: :confirmed)

    error = assert_raises(ActiveRecord::RecordInvalid) { item.identify!({ "remedy_name" => "Sulphur", "scale" => "CH" }, user: users(:marco)) }
    assert_equal [ :potency ], error.record.errors.attribute_names
    assert_equal [ "Vomica", nil, true ], item.reload.values_at(:remedy_name, :scale, :unclear)

    assert item.identify!({ "remedy_name" => "Sulphur", "scale" => "CH", "potency" => "30" }, user: users(:marco))
  end

  test "identify! asks for the full name when the recorded one could be several remedies or none" do
    %w[Natrum Vomica ?].each do |fragment|
      item = unclear_item(remedy_name: fragment)
      error = assert_raises(ActiveRecord::RecordInvalid) { item.identify!({ "potency" => "30", "scale" => "CH" }, user: users(:marco)) }
      assert_equal [ :remedy_name ], error.record.errors.attribute_names, fragment
      assert item.reload.unclear?
    end

    item = unclear_item(remedy_name: "Lachesis")
    item.identify!({ "potency" => "30", "scale" => "CH" }, user: users(:marco))
    assert_equal "Lachesis Mutus", item.reload.remedy_name
  end

  test "identify! needs a scan under review or confirmed" do
    item = unclear_item
    (ScanSession.statuses.keys - %w[pending_review confirmed]).each do |status|
      item.scan_session.update_column(:status, status)
      assert_raises(ScanSession::NotReviewable, status) { ScanItem.find(item.id).identify!({ "potency" => "30", "scale" => "CH" }, user: users(:marco)) }
      assert item.reload.unclear?
    end
  end

  private

  def unclear_item(remedy_name: "Vomica")
    scan_sessions(:pending_scan).scan_items.create!(remedy_name: remedy_name)
  end
end
