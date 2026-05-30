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
end
