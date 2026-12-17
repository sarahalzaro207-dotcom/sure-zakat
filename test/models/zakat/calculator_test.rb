require "test_helper"

class Zakat::CalculatorTest < ActiveSupport::TestCase
  MetalLine = Zakat::Calculator::MetalLine
  TradeLine = Zakat::Calculator::TradeLine

  AS_OF = Date.new(2026, 12, 5)
  # 1446-12-04 AH: its first hawl completes on 2026-05-21 and its second on
  # 2027-05-11, so exactly one hawl has elapsed at AS_OF.
  ONE_HAWL_AGO = Date.new(2025, 6, 1)
  # 1445-06-19 AH: hawls complete on 2024-12-21 and 2025-12-10, both before AS_OF.
  TWO_HAWLS_AGO = Date.new(2024, 1, 1)

  setup do
    @calculator = Zakat::Calculator.new(policy: Zakat::Policy::HANBALI_V1)
  end

  # Test fixtures for policies the project has NOT adopted. They exist only so
  # the arithmetic behind those policies can be exercised; none is a rule.
  def fixture_policy(**overrides)
    Zakat::Policy::HANBALI_V1.with(**overrides)
  end

  def trade_policy(**overrides)
    fixture_policy(trade_valuation: { "nisab_amount" => "20000", "currency" => "USD" }, **overrides)
  end

  def gold(key, quantity, held_since: ONE_HAWL_AGO, unit: "classical")
    MetalLine.new(key: key, metal: "gold", fine_quantity: BigDecimal(quantity), unit: unit, held_since: held_since)
  end

  def silver(key, quantity, held_since: ONE_HAWL_AGO, unit: "classical")
    MetalLine.new(key: key, metal: "silver", fine_quantity: BigDecimal(quantity), unit: unit, held_since: held_since)
  end

  test "40 mithqal of savings gold with a completed hawl owes 1 mithqal" do
    outcome = @calculator.metal_set(lines: [ gold("a", "40") ], as_of: AS_OF)

    assert_equal "CALCULATED_DUE", outcome.status
    assert_equal BigDecimal("1"), outcome.due_by_metal["gold"]
    assert_equal "mithqal", outcome.lines["a"].classical_unit
  end

  test "half a gold nisab and half a silver nisab pass the fractional aggregation test" do
    outcome = @calculator.metal_set(lines: [ gold("g", "10"), silver("s", "100") ], as_of: AS_OF)

    assert_equal BigDecimal("1"), outcome.combined_fraction
    assert_equal "CALCULATED_DUE", outcome.status
    assert_equal BigDecimal("0.25"), outcome.due_by_metal["gold"]
    assert_equal BigDecimal("2.5"), outcome.due_by_metal["silver"]
  end

  test "aggregation still waits for the hawl" do
    recent = AS_OF - 30
    outcome = @calculator.metal_set(lines: [ gold("g", "10", held_since: recent), silver("s", "100", held_since: recent) ], as_of: AS_OF)

    assert_equal "NOT_DUE_YET", outcome.status
    assert_empty outcome.due_by_metal
  end

  test "a combined fraction below 1 is below nisab whatever the market value" do
    outcome = @calculator.metal_set(lines: [ gold("g", "5"), silver("s", "50") ], as_of: AS_OF)

    assert_equal "BELOW_NISAB", outcome.status
    assert_equal BigDecimal("0.5"), outcome.combined_fraction
    assert_nil outcome.lines["g"].due_quantity
  end

  test "mixed metals are blocked when the policy does not adopt fractional aggregation" do
    calculator = Zakat::Calculator.new(policy: fixture_policy(gold_silver_fractional_aggregation: false))
    outcome = calculator.metal_set(lines: [ gold("g", "30"), silver("s", "300") ], as_of: AS_OF)

    assert_equal "DEFERRED_POLICY", outcome.status
    assert_equal "mixed_metal_aggregation_policy_missing", outcome.reason
  end

  test "grams are blocked without an adopted coefficient; classical units still calculate" do
    calculator = Zakat::Calculator.new(policy: fixture_policy(grams_per_mithqal: nil))
    blocked = calculator.metal_set(lines: [ gold("g", "100", unit: "gram") ], as_of: AS_OF)
    assert_equal "DEFERRED_POLICY", blocked.status
    assert_equal "gram_conversion_missing", blocked.reason
    assert_nil blocked.lines["g"].due_quantity

    classical = calculator.metal_set(lines: [ gold("g", "20") ], as_of: AS_OF)
    assert_equal "CALCULATED_DUE", classical.status
  end

  test "the shipped policy reads 85 g of gold and 595 g of silver as exactly one nisab" do
    gold_at_nisab = @calculator.metal_set(lines: [ gold("g", "85", unit: "gram") ], as_of: AS_OF)
    assert_equal BigDecimal("20"), gold_at_nisab.lines["g"].classical_quantity
    assert_equal "CALCULATED_DUE", gold_at_nisab.status
    assert_equal BigDecimal("0.5"), gold_at_nisab.due_by_metal["gold"]

    silver_at_nisab = @calculator.metal_set(lines: [ silver("s", "595", unit: "gram") ], as_of: AS_OF)
    assert_equal BigDecimal("200"), silver_at_nisab.lines["s"].classical_quantity
    assert_equal BigDecimal("5"), silver_at_nisab.due_by_metal["silver"]

    just_below = @calculator.metal_set(lines: [ gold("g", "84.99", unit: "gram") ], as_of: AS_OF)
    assert_equal "BELOW_NISAB", just_below.status
  end

  test "grams convert only through a documented coefficient" do
    # 5 is an arbitrary test value, not a mithqal weight.
    calculator = Zakat::Calculator.new(policy: fixture_policy(grams_per_mithqal: BigDecimal("5")))
    outcome = calculator.metal_set(lines: [ gold("g", "200", unit: "gram") ], as_of: AS_OF)

    assert_equal BigDecimal("40"), outcome.lines["g"].classical_quantity
    assert_equal BigDecimal("1"), outcome.due_by_metal["gold"]
  end

  test "recorded debt blocks metal rather than subtracting currency from weight" do
    outcome = @calculator.metal_set(lines: [ gold("g", "40") ], as_of: AS_OF, debt_recorded: true)

    assert_equal "DEFERRED_POLICY", outcome.status
    assert_equal "debt_allocation_policy_missing", outcome.reason
  end

  test "more than one elapsed hawl is deferred instead of showing a single year's amount" do
    outcome = @calculator.metal_set(lines: [ gold("g", "40", held_since: TWO_HAWLS_AGO) ], as_of: AS_OF)

    assert_equal "DEFERRED_HISTORICAL_CALCULATION", outcome.status
    assert_equal "DEFERRED_HISTORICAL_CALCULATION", outcome.lines["g"].status
    assert_equal "multiple_hawls_elapsed", outcome.lines["g"].reason
    assert_nil outcome.lines["g"].due_quantity
    assert_nil outcome.lines["g"].hawl
    assert_empty outcome.due_by_metal
  end

  test "a line with one elapsed hawl is still due beside a line with several" do
    outcome = @calculator.metal_set(lines: [ gold("old", "20", held_since: TWO_HAWLS_AGO), gold("new", "20") ], as_of: AS_OF)

    assert_equal "multiple_hawls_elapsed", outcome.lines["old"].reason
    assert_equal "CALCULATED_DUE", outcome.lines["new"].status
    assert_equal BigDecimal("0.5"), outcome.due_by_metal["gold"]
  end

  test "a missing held-since date defers the set instead of guessing the hawl" do
    outcome = @calculator.metal_set(lines: [ gold("g", "40", held_since: nil) ], as_of: AS_OF)

    assert_equal "DEFERRED_HISTORICAL_CALCULATION", outcome.status
    assert_nil outcome.lines["g"].due_quantity
  end

  test "an acquisition after the set's hawl started keeps its own hawl" do
    later = AS_OF - 40
    outcome = @calculator.metal_set(lines: [ gold("old", "20"), gold("new", "20", held_since: later) ], as_of: AS_OF)

    assert_equal "CALCULATED_DUE", outcome.lines["old"].status
    assert_equal "NOT_DUE_YET", outcome.lines["new"].status
    assert_equal BigDecimal("0.5"), outcome.due_by_metal["gold"]
  end

  test "nisab is compared exactly, with no rounding at the threshold" do
    held_since = Date.new(2026, 10, 1)

    assert_equal "BELOW_NISAB", @calculator.metal_set(lines: [ gold("a", "19.99999", held_since: held_since) ], as_of: AS_OF).status
    assert_equal "NOT_DUE_YET", @calculator.metal_set(lines: [ gold("a", "20", held_since: held_since) ], as_of: AS_OF).status
    assert_equal "NOT_DUE_YET", @calculator.metal_set(lines: [ gold("a", "20.00001", held_since: held_since) ], as_of: AS_OF).status
    assert_equal "BELOW_NISAB", @calculator.metal_set(lines: [ silver("a", "199.99999", held_since: held_since) ], as_of: AS_OF).status
    assert_equal "NOT_DUE_YET", @calculator.metal_set(lines: [ silver("a", "200", held_since: held_since) ], as_of: AS_OF).status

    mixed = @calculator.metal_set(lines: [ gold("g", "9.99999", held_since: held_since), silver("s", "100", held_since: held_since) ], as_of: AS_OF)
    assert_equal "BELOW_NISAB", mixed.status
    assert_equal BigDecimal("0.9999995"), mixed.combined_fraction
  end

  test "below nisab with a lot that cannot be measured yet is undetermined, keeping the verified fraction" do
    outcome = @calculator.metal_set(lines: [ gold("a", "10") ], as_of: AS_OF, unresolved_since: [ ONE_HAWL_AGO ])

    assert_equal "INVALID_OR_INCOMPLETE_DATA", outcome.status
    assert_equal "nisab_set_incomplete", outcome.reason
    assert_equal BigDecimal("0.5"), outcome.combined_fraction
    assert_equal BigDecimal("0.5"), outcome.lines["a"].nisab_fraction
    assert_nil outcome.lines["a"].due_quantity
    assert_empty outcome.due_by_metal

    assert_equal "BELOW_NISAB", @calculator.metal_set(lines: [ gold("a", "10") ], as_of: AS_OF).status
  end

  test "an unmeasured lot cannot undo a reached nisab, but may move a shared hawl start earlier" do
    lots = [ gold("older", "10", held_since: TWO_HAWLS_AGO), gold("newer", "15", held_since: ONE_HAWL_AGO) ]

    later = @calculator.metal_set(lines: lots, as_of: AS_OF, unresolved_since: [ Date.new(2026, 1, 1) ])
    assert_equal %w[CALCULATED_DUE CALCULATED_DUE], later.lines.values.map(&:status)

    [ nil, Date.new(2024, 6, 1) ].each do |unresolved|
      outcome = @calculator.metal_set(lines: lots, as_of: AS_OF, unresolved_since: [ unresolved ])

      assert_equal "INVALID_OR_INCOMPLETE_DATA", outcome.lines["older"].status
      assert_equal "hawl_start_undetermined", outcome.lines["older"].reason
      assert_nil outcome.lines["older"].due_quantity
      assert_equal "CALCULATED_DUE", outcome.lines["newer"].status
      assert_equal({ "gold" => BigDecimal("0.375") }, outcome.due_by_metal)
    end
  end

  test "only the owner's share counts" do
    # 40 mithqal held half and half: the owner's 20 is exactly nisab.
    outcome = @calculator.metal_set(lines: [ gold("g", BigDecimal("40") * BigDecimal("0.5")) ], as_of: AS_OF)

    assert_equal BigDecimal("0.5"), outcome.due_by_metal["gold"]
  end

  test "arithmetic is exact BigDecimal and rounding is display-only" do
    outcome = @calculator.metal_set(lines: [ gold("g", "33.333") ], as_of: AS_OF)

    assert_equal BigDecimal("0.833325"), outcome.due_by_metal["gold"]
    assert_kind_of BigDecimal, outcome.due_by_metal["gold"]
    assert_equal BigDecimal("0.8333"), @calculator.round_for_display(outcome.due_by_metal["gold"])
  end

  test "the same inputs and policy give the same result" do
    lines = [ gold("g", "12.5"), silver("s", "130") ]

    first = @calculator.metal_set(lines: lines, as_of: AS_OF).to_snapshot
    second = Zakat::Calculator.new(policy: Zakat::Policy::HANBALI_V1).metal_set(lines: lines, as_of: AS_OF).to_snapshot

    assert_equal first, second
  end

  test "trade assets are deferred without a trade valuation policy" do
    outcome = @calculator.trade_set(lines: [ TradeLine.new(key: "t", value: BigDecimal("40000"), currency: "USD", ownership_fraction: 1) ],
                                    hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF)

    assert_equal "DEFERRED_POLICY", outcome.status
    assert_equal "trade_valuation_policy_missing", outcome.reason
    assert_nil outcome.due
  end

  test "an eligible trade base of 40,000 with no debt owes 1,000" do
    calculator = Zakat::Calculator.new(policy: trade_policy)
    outcome = calculator.trade_set(lines: [ TradeLine.new(key: "t", value: BigDecimal("40000"), currency: "USD", ownership_fraction: BigDecimal("1")) ],
                                   hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF)

    assert_equal "CALCULATED_DUE", outcome.status
    assert_equal BigDecimal("1000"), outcome.due
  end

  test "trade debt is deducted before nisab when a debt policy is fixed" do
    calculator = Zakat::Calculator.new(policy: trade_policy(debt_allocation: "fixture"))
    ledger = Zakat::DebtLedger.new([ Zakat::DebtLedger::Liability.new(id: "loan", amount: BigDecimal("10000"), currency: "USD") ])
    ledger.allocate(liability_id: "loan", group: "G2", amount: "10000")

    outcome = calculator.trade_set(lines: [ TradeLine.new(key: "t", value: BigDecimal("40000"), currency: "USD", ownership_fraction: BigDecimal("1")) ],
                                   hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF, debt_ledger: ledger)

    assert_equal BigDecimal("30000"), outcome.net
    assert_equal BigDecimal("750"), outcome.due
  end

  test "trade debt only partly allocated is deferred, not under-deducted" do
    calculator = Zakat::Calculator.new(policy: trade_policy(debt_allocation: "fixture"))
    ledger = Zakat::DebtLedger.new([ Zakat::DebtLedger::Liability.new(id: "loan", amount: BigDecimal("10000"), currency: "USD") ])
    ledger.allocate(liability_id: "loan", group: "G2", amount: "4000")

    outcome = calculator.trade_set(lines: [ TradeLine.new(key: "t", value: BigDecimal("40000"), currency: "USD", ownership_fraction: BigDecimal("1")) ],
                                   hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF, debt_ledger: ledger)

    assert_equal "DEFERRED_POLICY", outcome.status
    assert_equal "debt_allocation_incomplete", outcome.reason
    assert_nil outcome.due
  end

  test "trade debt in a ledger with no allocations is deferred" do
    calculator = Zakat::Calculator.new(policy: trade_policy(debt_allocation: "fixture"))
    ledger = Zakat::DebtLedger.new([ Zakat::DebtLedger::Liability.new(id: "loan", amount: BigDecimal("10000"), currency: "USD") ])

    outcome = calculator.trade_set(lines: [ TradeLine.new(key: "t", value: BigDecimal("40000"), currency: "USD", ownership_fraction: BigDecimal("1")) ],
                                   hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF, debt_ledger: ledger)

    assert_equal "debt_allocation_incomplete", outcome.reason
  end

  test "a trade hawl started more than one hawl ago is deferred" do
    calculator = Zakat::Calculator.new(policy: trade_policy)
    outcome = calculator.trade_set(lines: [ TradeLine.new(key: "t", value: BigDecimal("40000"), currency: "USD", ownership_fraction: BigDecimal("1")) ],
                                   hawl_start_on: TWO_HAWLS_AGO, as_of: AS_OF)

    assert_equal "DEFERRED_HISTORICAL_CALCULATION", outcome.status
    assert_equal "multiple_hawls_elapsed", outcome.reason
    assert_nil outcome.due
  end

  test "trade debt without a debt policy is deferred, not ignored" do
    ledger = Zakat::DebtLedger.new([ Zakat::DebtLedger::Liability.new(id: "loan", amount: BigDecimal("10000"), currency: "USD") ])
    outcome = Zakat::Calculator.new(policy: trade_policy).trade_set(
      lines: [ TradeLine.new(key: "t", value: BigDecimal("40000"), currency: "USD", ownership_fraction: BigDecimal("1")) ],
      hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF, debt_ledger: ledger
    )

    assert_equal "DEFERRED_POLICY", outcome.status
    assert_equal "debt_allocation_policy_missing", outcome.reason
  end

  test "trade items below nisab alone qualify together" do
    calculator = Zakat::Calculator.new(policy: trade_policy)
    lines = [
      TradeLine.new(key: "a", value: BigDecimal("12000"), currency: "USD", ownership_fraction: BigDecimal("1")),
      TradeLine.new(key: "b", value: BigDecimal("12000"), currency: "USD", ownership_fraction: BigDecimal("1"))
    ]

    outcome = calculator.trade_set(lines: lines, hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF)

    assert_equal "CALCULATED_DUE", outcome.status
    assert_equal BigDecimal("600"), outcome.due
  end

  test "a trade line with an unknown value is incomplete, not zero" do
    calculator = Zakat::Calculator.new(policy: trade_policy)
    outcome = calculator.trade_set(lines: [ TradeLine.new(key: "t", value: nil, currency: "USD", ownership_fraction: BigDecimal("1")) ],
                                   hawl_start_on: ONE_HAWL_AGO, as_of: AS_OF)

    assert_equal "INVALID_OR_INCOMPLETE_DATA", outcome.status
    assert_nil outcome.gross
  end

  test "a receivable's past periods are computed one by one, not by multiplying today's principal" do
    calculator = Zakat::Calculator.new(policy: fixture_policy(historical_receivables: "fixture"))
    periods = [
      Zakat::Calculator::ReceivablePeriod.new(label: "1446", base: BigDecimal("1000"), nisab_met: true),
      Zakat::Calculator::ReceivablePeriod.new(label: "1447", base: BigDecimal("1200"), nisab_met: true)
    ]

    outcome = calculator.receivable(periods: periods)

    assert_equal "ACCRUED_PAYMENT_DEFERRED", outcome.status
    assert_equal BigDecimal("55"), outcome.due
    assert_not_equal BigDecimal("1200") * 2 * BigDecimal("0.025"), outcome.due
  end

  test "a receivable with a missing period is deferred, not zero" do
    calculator = Zakat::Calculator.new(policy: fixture_policy(historical_receivables: "fixture"))
    periods = [ Zakat::Calculator::ReceivablePeriod.new(label: "1446", base: nil, nisab_met: true) ]

    outcome = calculator.receivable(periods: periods)

    assert_equal "DEFERRED_HISTORICAL_CALCULATION", outcome.status
    assert_nil outcome.due
  end

  CashLine = Zakat::Calculator::CashLine

  def cash(value, key: "bank")
    CashLine.new(key: key, value: BigDecimal(value), currency: "USD")
  end

  def cash_set(lines, points: [ [ AS_OF - 400, 2 ], [ AS_OF, 2 ] ], **options)
    @calculator.cash_set(lines: lines, nisab: BigDecimal("600"), currency: "USD", points: points, as_of: AS_OF, **options)
  end

  test "cash below the nisab is not due" do
    outcome = cash_set([ cash("599.99") ])

    assert_equal "BELOW_NISAB", outcome.status
  end

  test "cash exactly at the nisab with a complete hawl owes 2.5%" do
    outcome = cash_set([ cash("600") ], points: [ [ AS_OF - 400, 1 ], [ AS_OF, 1 ] ])

    assert_equal "CALCULATED_DUE", outcome.status
    assert_equal BigDecimal("15"), outcome.due
  end

  test "cash sums across accounts before the nisab test" do
    outcome = cash_set([ cash("400", key: "a"), cash("400", key: "b") ])

    assert_equal "CALCULATED_DUE", outcome.status
    assert_equal BigDecimal("20"), outcome.due
  end

  test "cash in a different currency than the nisab is deferred, not converted" do
    outcome = cash_set([ CashLine.new(key: "x", value: BigDecimal("5000"), currency: "EUR") ])

    assert_equal [ "DEFERRED_POLICY", "fiat_conversion_policy_missing" ], [ outcome.status, outcome.reason ]
  end

  test "cash with no history above the nisab is deferred, and more than one hawl is deferred too" do
    assert_equal "hawl_history_missing", cash_set([ cash("5000") ], points: []).reason
    assert_equal "multiple_hawls_elapsed", cash_set([ cash("5000") ], points: [ [ TWO_HAWLS_AGO, 2 ], [ AS_OF, 2 ] ]).reason
  end
end
