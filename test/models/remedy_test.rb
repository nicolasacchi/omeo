require "test_helper"

class RemedyTest < ActiveSupport::TestCase
  test "fill_percentage calculates correctly" do
    remedy = remedies(:belladonna)
    assert_equal 81.3, remedy.fill_percentage
  end

  test "fill_percentage returns 0 when total is zero" do
    remedy = Remedy.new(total_granules: 0, remaining_granules: 0)
    assert_equal 0, remedy.fill_percentage
  end

  test "fill_status returns green when above 50%" do
    assert_equal :green, remedies(:belladonna).fill_status
  end

  test "fill_status returns red when below 20%" do
    assert_equal :red, remedies(:nux_vomica).fill_status
  end

  test "low_stock? detects low stock remedies" do
    assert remedies(:nux_vomica).low_stock?(20)
    refute remedies(:belladonna).low_stock?(20)
  end

  test "one dilution written in several ways is one remedy" do
    nux = remedies(:nux_vomica)
    [ [ "1M", "K" ], [ "1mk", "K" ], [ "MK", "K" ], [ " mk ", "" ] ].each do |potency, scale|
      nux.update!(potency: "200", scale: "K")
      nux.update!(potency: potency, scale: scale)
      assert_equal %w[MK K], nux.reload.values_at(:potency, :scale), [ potency, scale ].inspect
      assert_equal [ nux ], nux.family.remedies.with_dilution(potency, scale).to_a, [ potency, scale ].inspect
    end

    again = nux.family.remedies.build(name: nux.name, potency: "1M", scale: "K", total_granules: 80, remaining_granules: 80)
    refute again.valid?
    assert again.errors.of_kind?(:name, :taken)
  end

  test "different dilutions stay different remedies" do
    [ %w[1M CH], %w[1000 K], %w[200 CH], %w[6 LM] ].each do |potency, scale|
      remedy = families(:rossi).remedies.create!(name: "Sulphur", potency: potency, scale: scale, total_granules: 80, remaining_granules: 80)
      assert_equal [ potency, scale ], remedy.reload.values_at(:potency, :scale)
    end
  end

  test "display_name formats correctly" do
    assert_equal "Belladonna 30CH", remedies(:belladonna).display_name
  end

  test "brands_list splits comma-separated brands" do
    remedy = Remedy.new(brands: "Boiron, Cemon Dynamis")
    assert_equal [ "Boiron", "Cemon Dynamis" ], remedy.brands_list
  end

  test "add_brand does not duplicate" do
    remedy = remedies(:belladonna)
    remedy.add_brand("Boiron")
    assert_equal [ "Boiron" ], remedy.brands_list
  end

  test "add_brand appends new brand" do
    remedy = remedies(:belladonna)
    remedy.add_brand("UNDA")
    assert_includes remedy.brands_list, "UNDA"
    assert_includes remedy.brands_list, "Boiron"
  end

  test "unique index prevents duplicate remedy in same family" do
    assert_raises(ActiveRecord::RecordInvalid) do
      Remedy.create!(
        family: families(:rossi),
        name: "Belladonna",
        potency: "30",
        scale: "CH"
      )
    end
  end

  test "remaining_granules cannot exceed total_granules" do
    remedy = remedies(:belladonna) # 65/80
    remedy.remaining_granules = 100
    refute remedy.valid?
    assert remedy.errors[:remaining_granules].any?
  end

  test "a blank capacity is a validation error" do
    remedy = remedies(:belladonna)
    refute remedy.update(total_granules: "")
    assert remedy.errors.of_kind?(:total_granules, :not_a_number)
  end

  test "low_stock? agrees with the SQL scope near the threshold (unrounded ratio)" do
    # 1996/10000 = 19.96%, which rounds to 20.0%. The predicate must NOT use the
    # rounded fill_percentage, or it would disagree with the low_stock scope.
    remedy = families(:rossi).remedies.create!(
      name: "Edgecase", potency: "30", scale: "CH", total_granules: 10_000, remaining_granules: 1_996
    )
    assert remedy.low_stock?(20), "19.96% must read as low (matches the SQL scope)"
    assert_includes families(:rossi).remedies.low_stock(20).to_a, remedy
  end

  test "low_stock? is false for a zero-capacity remedy (matches the scope)" do
    remedy = Remedy.new(total_granules: 0, remaining_granules: 0)
    refute remedy.low_stock?(20)
  end

  test "location is squished and blank becomes nil" do
    remedy = remedies(:belladonna)
    remedy.update!(location: "  Kitchen   drawer ")
    assert_equal "Kitchen drawer", remedy.reload.location
    remedy.update!(location: "  ")
    assert_nil remedy.reload.location
  end

  test "location is limited to 80 characters" do
    remedy = remedies(:belladonna)
    assert remedy.update(location: "a" * 80)
    refute remedy.update(location: "a" * 81)
  end

  test "to_restock is low or requested remedies, within the family" do
    remedies(:bianchi_arnica).update!(restock_requested_at: Time.current)
    rossi = families(:rossi).remedies
    assert_equal [ remedies(:nux_vomica) ], rossi.to_restock(20).to_a

    remedies(:belladonna).update!(restock_requested_at: Time.current)
    assert_equal [ remedies(:belladonna), remedies(:nux_vomica) ], rossi.to_restock(20).order(:name).to_a
  end

  test "expiring_within includes the last day and already expired remedies" do
    remedy = remedies(:belladonna)
    { 1.day.ago => true, 60.days.from_now => true, 61.days.from_now => false }.each do |time, expected|
      remedy.update!(expires_on: time.to_date)
      assert_equal expected, families(:rossi).remedies.expiring_within(60.days).include?(remedy), "expires #{time.to_date}"
    end
  end

  test "a remedy is still good on its expiry date" do
    assert Remedy.new(expires_on: Date.yesterday).expired?
    refute Remedy.new(expires_on: Date.current).expired?
    refute Remedy.new(expires_on: nil).expired?
  end

  test "add_tube! grows stock and capacity and logs who restocked" do
    remedy = remedies(:nux_vomica) # 12/80
    remedy.update!(restock_requested_at: Time.current)

    adjustment = remedy.add_tube!(granules: 80, user: users(:sofia))

    remedy.reload
    assert_equal [ 92, 160 ], [ remedy.remaining_granules, remedy.total_granules ]
    assert_nil remedy.restock_requested_at
    assert adjustment.restock?
    assert_equal [ 12, 92, 80 ], [ adjustment.previous_granules, adjustment.new_granules, adjustment.delta ]
    assert_equal users(:sofia), adjustment.user
  end

  test "add_tube! forgets the empty tubes, however often the remedy is bought" do
    remedy = remedies(:nux_vomica) # 12/80
    5.times do
      remedy.update!(remaining_granules: 12)
      remedy.add_tube!(granules: 80, user: users(:marco))
      assert_equal [ 92, 160 ], stock(remedy)
    end

    remedy.update!(remaining_granules: 0)
    remedy.add_tube!(granules: 80, user: users(:marco))
    assert_equal [ 80, 80 ], stock(remedy)
  end

  test "add_tube! with several tubes counts the old ones by the size of one" do
    remedy = remedies(:nux_vomica)
    remedy.update!(total_granules: 240)
    remedy.add_tube!(granules: 160, tube_size: 80, user: users(:marco))
    assert_equal [ 172, 240 ], stock(remedy)
  end

  test "add_tube! with a tube of another size" do
    remedy = remedies(:nux_vomica) # 12/80
    remedy.add_tube!(granules: 140, user: users(:marco))
    assert_equal [ 152, 220 ], stock(remedy)

    remedy.update!(remaining_granules: 100)
    remedy.add_tube!(granules: 80, user: users(:marco))
    assert_equal [ 180, 240 ], stock(remedy)
  end

  test "a tube bought during a course leaves room for the granules a cancel gives back" do
    remedy = create_remedy("Sulphur", total_granules: 160)
    course = prescribe(remedy, days: 10)
    assert_equal [ 70, 160 ], stock(remedy)

    remedy.add_tube!(granules: 80, user: users(:marco))
    assert_equal [ 150, 240 ], stock(remedy)

    course.cancel_and_restore!
    assert_equal [ 240, 240 ], stock(remedy)
  end

  test "booked_granules is what active courses have not used yet" do
    remedy = remedies(:belladonna) # its fixture course has run out
    assert_equal 0, remedy.booked_granules

    course = prescribe(remedy, days: 3)
    assert_equal 27, remedy.reload.booked_granules
    travel(1.day + 1.minute) { assert_equal 18, remedy.booked_granules }

    course.cancel_and_restore!
    assert_equal 0, remedy.reload.booked_granules
  end

  test "finish! empties the remedy for good and keeps its history" do
    remedy = remedies(:nux_vomica) # 12/80, low
    remedy.update!(restock_requested_at: Time.current)

    assert_no_difference("Prescription.count") { remedy.finish!(user: users(:sofia)) }

    assert_equal [ 0, 0 ], stock(remedy)
    refute remedy.low_stock?
    assert_empty families(:rossi).remedies.to_restock(20)
    adjustment = remedy.inventory_adjustments.sole
    assert adjustment.finished?
    assert_equal [ 12, 0, -12, users(:sofia) ],
      [ adjustment.previous_granules, adjustment.new_granules, adjustment.delta, adjustment.user ]

    assert_no_difference("InventoryAdjustment.count") { remedy.finish!(user: users(:sofia)) }
  end

  test "a finished remedy no longer counts as expiring" do
    remedy = remedies(:nux_vomica)
    remedy.update!(expires_on: 1.day.ago)
    remedy.finish!(user: users(:marco))
    assert_empty families(:rossi).remedies.expiring_within(60.days)
  end

  test "a finished remedy can be bought again" do
    remedy = remedies(:nux_vomica)
    remedy.finish!(user: users(:marco))
    remedy.add_tube!(granules: 80, user: users(:marco))
    assert_equal [ 80, 80 ], stock(remedy)
  end

  test "a remedy with a running course is finished only after the course is cancelled" do
    remedy = create_remedy("Sulphur")
    remedy.update!(restock_requested_at: Time.current)
    course = prescribe(remedy, days: 3)

    assert_no_difference("InventoryAdjustment.count") do
      assert_raises(Remedy::RunningCourse) { remedy.finish!(user: users(:marco)) }
    end
    assert_equal [ 53, 80 ], stock(remedy)
    assert remedy.restock_requested_at

    course.cancel_and_restore!
    remedy.finish!(user: users(:marco))
    assert_equal [ 0, 0 ], stock(remedy)
  end

  test "by_fill orders ascending by fill ratio in SQL" do
    ordered = families(:rossi).remedies.by_fill.to_a
    # nux_vomica 12/80 = 15% is the lowest-filled rossi remedy.
    assert_equal "Nux Vomica", ordered.first.name
    assert_operator ordered.first.fill_percentage, :<=, ordered.last.fill_percentage
  end

  test "search matches every word against name, potency and scale in any order" do
    family = families(:rossi)
    assert_equal [ remedies(:belladonna) ], family.remedies.search("30ch bella").to_a
    assert_empty family.remedies.search("belladonna 200")
    assert_empty family.remedies.search("%")
  end

  test "search finds Korsakov potencies as stored and as spoken" do
    family = families(:rossi)
    remedy = remedies(:nux_vomica)
    { "MK" => %w[1mk 1M mk], "XMK" => %w[10mk 10m XMK], "LMK" => %w[50MK 50m lmk] }.each do |potency, words|
      remedy.update!(potency: potency)
      words.each { |word| assert_equal [ remedy ], family.remedies.search("nux #{word}").to_a, "#{potency} as #{word}" }
    end
    assert_empty family.remedies.search("nux 10mk")
  end

  test "named takes a complete name or an abbreviation for that remedy only" do
    sulphur = create_remedy("Sulphur")
    create_remedy("Sulphur Iodatum")
    assert_named "sulphur", sulphur
    assert_named "Bell.", remedies(:belladonna)
    assert_named "Nux Moschata"
  end

  test "named searches a fragment, unless a remedy has exactly that name" do
    forte = create_remedy("Zzyzx Forte")
    families(:bianchi).remedies.create!(name: "Zzyzx", potency: "30", scale: "CH")
    assert_named "zzyzx", forte

    plain = create_remedy("Zzyzx")
    assert_named "zzyzx", plain
    assert_named "zzy", plain, forte
  end

  private

  def stock(remedy) = remedy.reload.values_at(:remaining_granules, :total_granules)

  def create_remedy(name, total_granules: 80)
    families(:rossi).remedies.create!(
      name: name, potency: "30", scale: "CH", total_granules: total_granules, remaining_granules: total_granules
    )
  end

  # 9 granules a day.
  def prescribe(remedy, days:)
    Prescription.prescribe!(
      family: remedy.family, user: users(:marco), remedy: remedy, granules_per_dose: 3, doses_per_day: 3, days: days
    ).sole
  end

  def assert_named(text, *expected)
    assert_equal expected.map(&:name).sort, families(:rossi).remedies.named(text).map(&:name).sort, text
  end
end
