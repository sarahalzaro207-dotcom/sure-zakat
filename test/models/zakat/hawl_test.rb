require "test_helper"

class Zakat::HawlTest < ActiveSupport::TestCase
  test "a hawl is one Hijri year, converted back to Gregorian" do
    period = Zakat::Hawl.period_from(Date.new(2025, 3, 15))

    assert_equal "1446-09-15", period.start_hijri.to_s
    assert_equal "1447-09-15", period.due_hijri.to_s
    assert_equal Date.new(2026, 3, 4), period.due_on
    assert_equal "islamic-tabular-civil", period.calendar_method
    assert_not period.month_end_adjusted
    # Neither a Gregorian anniversary nor a fixed 365-day offset.
    assert_not_equal Date.new(2026, 3, 15), period.due_on
  end

  test "a lunar month-end start uses the last valid day of the due month" do
    period = Zakat::Hawl.period_from(Date.new(2024, 7, 7)) # 30 Dhu al-Hijjah 1445

    assert_equal "1446-12-29", period.due_hijri.to_s
    assert_equal Date.new(2025, 6, 26), period.due_on
    assert period.month_end_adjusted
  end

  test "the hawl is not complete the day before it is due" do
    period = Zakat::Hawl.period_from(Date.new(2025, 3, 15))

    assert_not period.complete_on?(Date.new(2026, 3, 3))
    assert period.complete_on?(Date.new(2026, 3, 4))
  end

  test "gross wealth reaching nisab but reduced below it by debt starts no hawl" do
    # Ratios are net of recognized debt, supplied by the caller.
    state, start = Zakat::Hawl.current_start([ [ Date.new(2025, 1, 1), BigDecimal("0.8") ] ])

    assert_equal :below_nisab, state
    assert_nil start
  end

  test "the hawl starts on the date net wealth first reaches nisab" do
    points = [
      [ Date.new(2025, 1, 1), BigDecimal("0.5") ],
      [ Date.new(2025, 4, 10), BigDecimal("1.0") ],
      [ Date.new(2025, 6, 1), BigDecimal("1.4") ]
    ]

    assert_equal [ :started, Date.new(2025, 4, 10) ], Zakat::Hawl.current_start(points)
  end

  test "falling below nisab restarts the hawl when it is reached again" do
    points = [
      [ Date.new(2025, 1, 1), BigDecimal("1.2") ],
      [ Date.new(2025, 5, 1), BigDecimal("0.9") ],
      [ Date.new(2025, 8, 1), BigDecimal("1.1") ]
    ]

    assert_equal [ :started, Date.new(2025, 8, 1) ], Zakat::Hawl.current_start(points)
  end

  test "an unknown point makes the start unknown rather than zero" do
    points = [ [ Date.new(2025, 1, 1), BigDecimal("1.2") ], [ Date.new(2025, 5, 1), nil ] ]

    assert_equal [ :unknown, nil ], Zakat::Hawl.current_start(points)
  end
end
