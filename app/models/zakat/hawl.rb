# Hawl dates. Pure functions: no records, no clock.
module Zakat
  module Hawl
    Period = Data.define(:start_on, :start_hijri, :due_hijri, :due_on, :calendar_method, :month_end_adjusted) do
      def complete_on?(date)
        date >= due_on
      end

      def to_snapshot
        {
          "start_on" => start_on.iso8601,
          "start_hijri" => start_hijri.to_s,
          "due_hijri" => due_hijri.to_s,
          "due_on" => due_on.iso8601,
          "calendar_method" => calendar_method,
          "month_end_adjusted" => month_end_adjusted
        }
      end
    end

    module_function

    # Converts the Gregorian start to Hijri, advances one Hijri year, and
    # converts the due date back. Both dates and the method are kept.
    def period_from(start_on, calendar: HijriCalendar)
      start_hijri = calendar.from_gregorian(start_on)
      due_hijri = calendar.advance_one_year(start_hijri)

      Period.new(
        start_on: start_on,
        start_hijri: start_hijri,
        due_hijri: due_hijri,
        due_on: calendar.to_gregorian(due_hijri),
        calendar_method: calendar::METHOD,
        month_end_adjusted: due_hijri.day != start_hijri.day
      )
    end

    # The start of the current hawl from a step series of [date, ratio] points,
    # where ratio is net eligible wealth over nisab from that date on. The hawl
    # starts on the first date the ratio reaches 1 and restarts after any drop
    # below 1. Hanbali continuity exceptions are not modelled, so a series that
    # needs them must not be built for this function.
    #
    # Returns [:started, date], [:below_nisab, nil] or [:unknown, nil] when any
    # point's ratio is unknown -- an unknown point is never read as zero.
    def current_start(points)
      start_on = nil

      points.sort_by(&:first).each do |date, ratio|
        return [ :unknown, nil ] if ratio.nil?

        if ratio >= 1
          start_on ||= date
        else
          start_on = nil
        end
      end

      start_on ? [ :started, start_on ] : [ :below_nisab, nil ]
    end
  end
end
