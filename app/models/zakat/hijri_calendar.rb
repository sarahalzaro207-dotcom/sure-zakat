# The arithmetic (tabular) Islamic calendar, civil epoch: 1 Muharram 1 AH is
# Friday 16 July 622 Julian (Julian Day Number 1948440), with leap years at
# positions 2, 5, 7, 10, 13, 16, 18, 21, 24, 26 and 29 of each 30-year cycle,
# as described in Reingold & Dershowitz, "Calendrical Calculations". It is
# deterministic and documented; it can differ by a day or two from sighting-
# based or Umm al-Qura dates, which is why every hawl result carries METHOD.
module Zakat
  module HijriCalendar
    METHOD = "islamic-tabular-civil".freeze
    EPOCH_JDN = 1_948_440

    HijriDate = Data.define(:year, :month, :day) do
      def to_s
        format("%04d-%02d-%02d", year, month, day)
      end
    end

    module_function

    def leap_year?(year)
      ((14 + 11 * year) % 30) < 11
    end

    def month_length(year, month)
      return 30 if month.odd?
      return 30 if month == 12 && leap_year?(year)

      29
    end

    def to_jdn(year, month, day)
      day +
        (59 * (month - 1) + 1) / 2 +
        (year - 1) * 354 +
        (3 + 11 * year) / 30 +
        EPOCH_JDN - 1
    end

    def from_gregorian(date)
      jdn = date.jd
      year = (30 * (jdn - EPOCH_JDN) + 10_646) / 10_631
      year -= 1 while jdn < to_jdn(year, 1, 1)
      year += 1 while jdn >= to_jdn(year + 1, 1, 1)

      month = 1
      month += 1 while month < 12 && jdn >= to_jdn(year, month + 1, 1)

      HijriDate.new(year: year, month: month, day: jdn - to_jdn(year, month, 1) + 1)
    end

    def to_gregorian(hijri)
      raise ArgumentError, "invalid Hijri date #{hijri}" unless valid?(hijri)

      Date.jd(to_jdn(hijri.year, hijri.month, hijri.day))
    end

    def valid?(hijri)
      hijri.month.between?(1, 12) && hijri.day.between?(1, month_length(hijri.year, hijri.month))
    end

    # The same day and month one Hijri year later. A day that does not exist in
    # the target month (30 Dhu al-Hijjah after a leap year) moves to that
    # month's last day, so the hawl never runs into the following month.
    def advance_one_year(hijri)
      year = hijri.year + 1
      day = [ hijri.day, month_length(year, hijri.month) ].min
      HijriDate.new(year: year, month: hijri.month, day: day)
    end
  end
end
