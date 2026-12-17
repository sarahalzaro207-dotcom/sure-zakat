# Pure, deterministic Hanbali arithmetic over already-classified inputs. It
# reads no records and no clock: the same inputs and policy give the same
# result. Every quantity is BigDecimal and nothing is rounded before a
# threshold comparison; rounding is a display concern (see #round_for_display).
#
# A missing policy dependency, fact or history returns an explicit status for
# the affected lines; it is never read as zero.
module Zakat
  class Calculator
    # A physical metal line, already reduced to the owner's share of fine metal.
    # unit is "gram" or "classical" (mithqal for gold, dirham for silver).
    MetalLine = Data.define(:key, :metal, :fine_quantity, :unit, :held_since)

    # A trade asset valued at the completed hawl, before the owner's share.
    TradeLine = Data.define(:key, :value, :currency, :ownership_fraction)

    # One historical period of a receivable; base nil means not reconstructible.
    ReceivablePeriod = Data.define(:label, :base, :nisab_met)

    LineOutcome = Data.define(:status, :reason, :classical_quantity, :classical_unit, :nisab_fraction, :due_quantity, :hawl) do
      def to_snapshot
        {
          "status" => status,
          "reason" => reason,
          "classical_quantity" => classical_quantity&.to_s("F"),
          "classical_unit" => classical_unit,
          "nisab_fraction" => nisab_fraction&.to_s("F"),
          "due_quantity" => due_quantity&.to_s("F"),
          "hawl" => hawl&.to_snapshot
        }
      end
    end

    SetOutcome = Data.define(:status, :reason, :lines, :combined_fraction, :hawl_start_on, :due_by_metal) do
      def to_snapshot
        {
          "status" => status,
          "reason" => reason,
          "combined_fraction" => combined_fraction&.to_s("F"),
          "hawl_start_on" => hawl_start_on&.iso8601,
          "due_by_metal" => due_by_metal.transform_values { |v| v.to_s("F") },
          "lines" => lines.transform_values(&:to_snapshot)
        }
      end
    end

    AmountOutcome = Data.define(:status, :reason, :gross, :deducted, :net, :due, :hawl) do
      def to_snapshot
        {
          "status" => status,
          "reason" => reason,
          "gross" => gross&.to_s("F"),
          "deducted" => deducted&.to_s("F"),
          "net" => net&.to_s("F"),
          "due" => due&.to_s("F"),
          "hawl" => hawl&.to_snapshot
        }
      end
    end

    ZERO = BigDecimal("0")

    attr_reader :policy

    def initialize(policy: Policy.current)
      @policy = policy
    end

    # G1: gold and silver held as savings, spending reserve or for rental.
    #
    # Nisab is tested on classical weight (mithqal / dirham); a gram line needs
    # the policy's documented coefficient. Gold and silver are aggregated by
    # nisab fraction where the policy adopts it (S2), never by market value.
    # The set's hawl starts when the combined fraction first reaches 1; a line
    # acquired after that keeps its own hawl from its own date (S1). When more
    # than one hawl has elapsed, each past year needs its own base and any
    # payments made, which Sure does not record, so the line is deferred
    # rather than shown as a single year's amount.
    #
    # unresolved_since lists one held-since date (nil when unknown) for each
    # lot that may belong to this set but lacks the facts to be measured. Such
    # a lot can only add metal, so it never undoes a reached nisab, but below
    # nisab it may: the verdict is then undetermined, not below nisab. It can
    # also move the set's hawl start earlier, so a lot whose hawl starts with
    # the set (rather than on its own date) is undetermined when an unresolved
    # lot may be older than that start.
    def metal_set(lines:, as_of:, debt_recorded: false, unresolved_since: [])
      return SetOutcome.new(status: nil, reason: nil, lines: {}, combined_fraction: nil, hawl_start_on: nil, due_by_metal: {}) if lines.empty?

      classical = lines.to_h { |line| [ line.key, to_classical(line) ] }
      return blocked_set(lines, "DEFERRED_POLICY", "gram_conversion_missing") if classical.values.any?(&:nil?)

      if lines.map(&:metal).uniq.size > 1 && !policy.gold_silver_fractional_aggregation
        return blocked_set(lines, "DEFERRED_POLICY", "mixed_metal_aggregation_policy_missing")
      end

      # Debt is in currency and these lines are in weight: deducting it needs an
      # allocation policy and a valuation of metal in that currency.
      return blocked_set(lines, "DEFERRED_POLICY", "debt_allocation_policy_missing") if debt_recorded

      return blocked_set(lines, "DEFERRED_HISTORICAL_CALCULATION", "hawl_history_missing") if lines.any? { |l| l.held_since.nil? }
      return blocked_set(lines, "INVALID_OR_INCOMPLETE_DATA", "held_since_in_future") if lines.any? { |l| l.held_since > as_of }

      fractions = lines.to_h { |line| [ line.key, classical[line.key] / policy.nisab_for(line.metal) ] }
      combined = fractions.values.sum(ZERO)

      if combined < 1 && !unresolved_since.empty?
        outcomes = lines.to_h do |line|
          [ line.key, line_outcome("INVALID_OR_INCOMPLETE_DATA", "nisab_set_incomplete", line, classical, fractions) ]
        end
        return SetOutcome.new(status: "INVALID_OR_INCOMPLETE_DATA", reason: "nisab_set_incomplete", lines: outcomes, combined_fraction: combined, hawl_start_on: nil, due_by_metal: {})
      end

      if combined < 1
        outcomes = lines.to_h do |line|
          [ line.key, line_outcome("BELOW_NISAB", "below_nisab", line, classical, fractions) ]
        end
        return SetOutcome.new(status: "BELOW_NISAB", reason: "below_nisab", lines: outcomes, combined_fraction: combined, hawl_start_on: nil, due_by_metal: {})
      end

      points = lines.map(&:held_since).uniq.sort.map do |date|
        [ date, lines.select { |l| l.held_since <= date }.sum(ZERO) { |l| fractions[l.key] } ]
      end
      _state, set_start = Hawl.current_start(points)
      start_may_be_earlier = unresolved_since.any? { |date| date.nil? || date < set_start }

      due_by_metal = Hash.new(ZERO)
      outcomes = lines.to_h do |line|
        period = Hawl.period_from([ set_start, line.held_since ].max, calendar: policy.calendar)

        if start_may_be_earlier && line.held_since < set_start
          [ line.key, line_outcome("INVALID_OR_INCOMPLETE_DATA", "hawl_start_undetermined", line, classical, fractions) ]
        elsif multiple_hawls_elapsed?(period, as_of)
          [ line.key, line_outcome("DEFERRED_HISTORICAL_CALCULATION", "multiple_hawls_elapsed", line, classical, fractions) ]
        elsif period.complete_on?(as_of)
          due = classical[line.key] * policy.rate
          due_by_metal[line.metal] += due
          [ line.key, line_outcome("CALCULATED_DUE", "hawl_complete", line, classical, fractions, due: due, hawl: period) ]
        else
          [ line.key, line_outcome("NOT_DUE_YET", "hawl_incomplete", line, classical, fractions, hawl: period) ]
        end
      end

      status = if outcomes.values.any? { |o| o.status == "CALCULATED_DUE" }
        "CALCULATED_DUE"
      elsif outcomes.values.any? { |o| o.status == "DEFERRED_HISTORICAL_CALCULATION" }
        "DEFERRED_HISTORICAL_CALCULATION"
      elsif outcomes.values.any? { |o| o.status == "INVALID_OR_INCOMPLETE_DATA" }
        "INVALID_OR_INCOMPLETE_DATA"
      else
        "NOT_DUE_YET"
      end
      SetOutcome.new(status: status, reason: nil, lines: outcomes, combined_fraction: combined, hawl_start_on: set_start, due_by_metal: due_by_metal.to_h)
    end

    # G2 non-metal trade assets valued in currency. Needs a documented trade
    # valuation policy ({ "nisab_amount" =>, "currency" => }) giving the nisab
    # in that currency (S7); without it the result is deferred, not zero.
    # Deductible debt is taken from the ledger's G2 allocations before nisab;
    # debt the ledger has not fully allocated defers the result.
    def trade_set(lines:, hawl_start_on:, as_of:, debt_ledger: nil)
      valuation = policy.trade_valuation
      return amount_outcome("DEFERRED_POLICY", "trade_valuation_policy_missing") if valuation.nil?
      return amount_outcome("INVALID_OR_INCOMPLETE_DATA", "trade_value_or_share_missing") if lines.any? { |l| l.value.nil? || l.ownership_fraction.nil? }

      currency = valuation.fetch("currency")
      return amount_outcome("DEFERRED_POLICY", "fiat_conversion_policy_missing") if lines.any? { |l| l.currency != currency }

      gross = lines.sum(ZERO) { |l| l.value * l.ownership_fraction }

      if debt_ledger&.liabilities&.any?
        return amount_outcome("DEFERRED_POLICY", "debt_allocation_policy_missing", gross: gross) if policy.debt_allocation.nil?
        return amount_outcome("DEFERRED_POLICY", "debt_allocation_incomplete", gross: gross) if debt_ledger.unallocated?

        begin
          deducted = debt_ledger.allocated_to("G2", currency: currency)
        rescue DebtLedger::CurrencyMismatchError
          return amount_outcome("DEFERRED_POLICY", "fiat_conversion_policy_missing", gross: gross)
        end
      else
        deducted = ZERO
      end

      net = [ gross - deducted, ZERO ].max
      nisab = BigDecimal(valuation.fetch("nisab_amount").to_s)
      return amount_outcome("BELOW_NISAB", "below_nisab", gross: gross, deducted: deducted, net: net) if net < nisab
      return amount_outcome("DEFERRED_HISTORICAL_CALCULATION", "hawl_history_missing", gross: gross, deducted: deducted, net: net) if hawl_start_on.nil?

      period = Hawl.period_from(hawl_start_on, calendar: policy.calendar)
      if multiple_hawls_elapsed?(period, as_of)
        return amount_outcome("DEFERRED_HISTORICAL_CALCULATION", "multiple_hawls_elapsed", gross: gross, deducted: deducted, net: net)
      end
      unless period.complete_on?(as_of)
        return amount_outcome("NOT_DUE_YET", "hawl_incomplete", gross: gross, deducted: deducted, net: net, hawl: period)
      end

      amount_outcome("CALCULATED_DUE", "hawl_complete", gross: gross, deducted: deducted, net: net, due: net * policy.rate, hawl: period)
    end

    # G7 cash and bank balances, valued in one currency against a nisab that
    # is already in that currency (the policy takes the lower of the gold and
    # silver nisab at the day's price). points is the history of total cash
    # over nisab as [date, ratio]; the hawl starts the last time it reached 1
    # and restarted after any drop below. Recorded debt blocks the result,
    # because no debt allocation policy is adopted. A year of history that
    # Sure does not hold is deferred, never read as a full year.
    CashLine = Data.define(:key, :value, :currency)

    def cash_set(lines:, nisab:, currency:, points:, as_of:, debt_recorded: false)
      return amount_outcome("DEFERRED_POLICY", "fiat_conversion_policy_missing") if lines.any? { |l| l.currency != currency }
      return amount_outcome("INVALID_OR_INCOMPLETE_DATA", "cash_value_missing") if lines.any? { |l| l.value.nil? }

      gross = lines.sum(ZERO) { |l| l.value }
      return amount_outcome("DEFERRED_POLICY", "debt_allocation_policy_missing", gross: gross) if debt_recorded
      return amount_outcome("BELOW_NISAB", "below_nisab", gross: gross, net: gross) if gross < nisab

      state, start_on = Hawl.current_start(points)
      return amount_outcome("DEFERRED_HISTORICAL_CALCULATION", "hawl_history_missing", gross: gross, net: gross) unless state == :started

      period = Hawl.period_from(start_on, calendar: policy.calendar)
      if multiple_hawls_elapsed?(period, as_of)
        return amount_outcome("DEFERRED_HISTORICAL_CALCULATION", "multiple_hawls_elapsed", gross: gross, net: gross)
      end
      return amount_outcome("NOT_DUE_YET", "hawl_incomplete", gross: gross, net: gross, hawl: period) unless period.complete_on?(as_of)

      amount_outcome("CALCULATED_DUE", "hawl_complete", gross: gross, net: gross, due: gross * policy.rate, hawl: period)
    end

    # G6 receivable: Zakat for every past period, owed on recovery (S10).
    # Each period is computed on its own reconstructed base; a missing period
    # defers the whole result rather than multiplying today's principal.
    def receivable(periods:, previous_payments: ZERO, collected: false)
      return amount_outcome("DEFERRED_POLICY", "historical_receivable_policy_missing") if policy.historical_receivables.nil?
      return amount_outcome("DEFERRED_HISTORICAL_CALCULATION", "receivable_history_missing") if periods.any? { |p| p.base.nil? || p.nisab_met.nil? }

      established = periods.select(&:nisab_met).sum(ZERO) { |p| p.base * policy.rate }
      unpaid = [ established - previous_payments, ZERO ].max

      amount_outcome(collected ? "CALCULATED_DUE" : "ACCRUED_PAYMENT_DEFERRED", collected ? "collected" : "payable_on_collection",
                     gross: established, deducted: previous_payments, net: unpaid, due: unpaid)
    end

    def round_for_display(value)
      value&.round(policy.display_scale, BigDecimal::ROUND_HALF_UP)
    end

    private
      # True when the hawl after the first one has also completed by as_of.
      def multiple_hawls_elapsed?(period, as_of)
        period.complete_on?(as_of) && Hawl.period_from(period.due_on, calendar: policy.calendar).complete_on?(as_of)
      end

      def to_classical(line)
        return line.fine_quantity if line.unit == "classical"

        grams = policy.gram_conversion_for(line.metal)
        grams && line.fine_quantity / grams
      end

      def line_outcome(status, reason, line, classical, fractions, due: nil, hawl: nil)
        LineOutcome.new(
          status: status,
          reason: reason,
          classical_quantity: classical[line.key],
          classical_unit: policy.classical_unit_for(line.metal),
          nisab_fraction: fractions[line.key],
          due_quantity: due,
          hawl: hawl
        )
      end

      def blocked_set(lines, status, reason)
        outcomes = lines.to_h do |line|
          [ line.key, LineOutcome.new(status: status, reason: reason, classical_quantity: nil, classical_unit: policy.classical_unit_for(line.metal),
                                     nisab_fraction: nil, due_quantity: nil, hawl: nil) ]
        end
        SetOutcome.new(status: status, reason: reason, lines: outcomes, combined_fraction: nil, hawl_start_on: nil, due_by_metal: {})
      end

      def amount_outcome(status, reason, gross: nil, deducted: nil, net: nil, due: nil, hawl: nil)
        AmountOutcome.new(status: status, reason: reason, gross: gross, deducted: deducted, net: net, due: due, hawl: hawl)
      end
  end
end
