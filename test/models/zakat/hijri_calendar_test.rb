require "test_helper"

# Fixtures were computed independently of this implementation with the
# Reingold & Dershowitz fixed-date algorithm ("Calendrical Calculations",
# tabular Islamic calendar, epoch RD 227015) and Python's proleptic Gregorian
# ordinals, which are RD numbers. 1 Ramadan 1445 = 11 March 2024 also matches
# the published Umm al-Qura date.
class Zakat::HijriCalendarTest < ActiveSupport::TestCase
  H = Zakat::HijriCalendar::HijriDate

  FIXTURES = {
    Date.new(622, 7, 19, Date::GREGORIAN) => [ 1, 1, 1 ],
    Date.new(2000, 1, 1) => [ 1420, 9, 24 ],
    Date.new(2024, 3, 11) => [ 1445, 9, 1 ],
    Date.new(2024, 7, 7) => [ 1445, 12, 30 ],
    Date.new(2024, 7, 8) => [ 1446, 1, 1 ],
    Date.new(2025, 1, 1) => [ 1446, 7, 1 ],
    Date.new(2025, 3, 1) => [ 1446, 9, 1 ],
    Date.new(2025, 6, 27) => [ 1447, 1, 1 ],
    Date.new(2026, 2, 18) => [ 1447, 9, 1 ],
    Date.new(2026, 12, 5) => [ 1448, 6, 24 ]
  }.freeze

  test "converts Gregorian dates to tabular Hijri dates and back" do
    FIXTURES.each do |gregorian, (year, month, day)|
      hijri = Zakat::HijriCalendar.from_gregorian(gregorian)

      assert_equal [ year, month, day ], [ hijri.year, hijri.month, hijri.day ], "for #{gregorian}"
      assert_equal gregorian, Zakat::HijriCalendar.to_gregorian(hijri), "round trip for #{gregorian}"
    end
  end

  test "leap years follow the 2, 5, 7, 10, 13, 16, 18, 21, 24, 26, 29 cycle" do
    leap = (1440..1451).select { |y| Zakat::HijriCalendar.leap_year?(y) }

    assert_equal [ 1442, 1445, 1447, 1450 ], leap
    assert_equal 30, Zakat::HijriCalendar.month_length(1445, 12)
    assert_equal 29, Zakat::HijriCalendar.month_length(1446, 12)
  end

  test "advancing one year from 30 Dhu al-Hijjah of a leap year lands on the 29th" do
    advanced = Zakat::HijriCalendar.advance_one_year(H.new(year: 1445, month: 12, day: 30))

    assert_equal H.new(year: 1446, month: 12, day: 29), advanced
  end

  test "rejects a day that does not exist" do
    assert_raises(ArgumentError) { Zakat::HijriCalendar.to_gregorian(H.new(year: 1446, month: 12, day: 30)) }
  end
end
