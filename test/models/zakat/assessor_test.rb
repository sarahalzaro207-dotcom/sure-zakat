require "test_helper"

class Zakat::AssessorTest < ActiveSupport::TestCase
  AS_OF = Date.new(2026, 12, 5)
  # Exactly one hawl has elapsed at AS_OF (due 2026-05-21; the next 2027-05-11).
  ONE_HAWL_AGO = Date.new(2025, 6, 1)
  # Two hawls have elapsed at AS_OF (due 2024-12-21 and 2025-12-10).
  TWO_HAWLS_AGO = Date.new(2024, 1, 1)

  setup do
    @family = families(:empty)
    @user = users(:empty)
  end

  def account(accountable, name:, balance: 1000, currency: "USD")
    @family.accounts.create!(owner: @user, name: name, balance: balance, currency: currency, accountable: accountable)
  end

  def declare(account, **attributes)
    Zakat::AssetProfile.create!(account: account, user: @user, **attributes)
  end

  def gold_savings(name: "Gold coins", grams_or_mithqal: "40", **overrides)
    acct = account(OtherAsset.new, name: name)
    declare(acct, **{ purpose: "savings", metal: "gold", metal_form: "coins", gross_weight: grams_or_mithqal, weight_unit: "classical",
                    karat: 24, ownership_percentage: 100, held_since: ONE_HAWL_AGO }.merge(overrides))
    acct
  end

  def assess
    Zakat::Assessor.new(user: @user, as_of: AS_OF, prices: NO_PRICES).call.to_snapshot
  end

  # Gold 100 USD/g makes the gold nisab 8,500; silver 1 USD/g makes the silver
  # nisab 595, which is the lower one and so the cash nisab.
  PRICES = Struct.new(:usd_per_gram).new({ "gold" => BigDecimal("100"), "silver" => BigDecimal("1") })
  NO_PRICES = Struct.new(:usd_per_gram).new(nil)

  def assess_cash_today(**options)
    Zakat::Assessor.new(user: @user, as_of: Date.current, prices: PRICES, **options).call.to_snapshot
  end

  def bank_balance_on(bank, date, amount)
    Balance.create!(account: bank, date: date, balance: amount, currency: bank.currency)
  end

  def line_for(snapshot, account)
    snapshot["lines"].find { |l| l["account_id"] == account.id }
  end

  test "a personal-use vehicle is exempt principal with an evaluated zero" do
    car = account(Vehicle.new, name: "Family car", balance: 40_000)
    declare(car, purpose: "personal_use")

    line = line_for(assess, car)

    assert_equal "G3", line["group"]
    assert_equal "EXEMPT_ASSET_PRINCIPAL", line["status"]
    assert_equal "personal_or_operating_use", line["reason"]
    assert_equal "0", line["zakat_amount"]
  end

  test "rental-only property is exempt principal and its rent is not assessed here" do
    flat = account(Property.new, name: "Rented flat", balance: 100_000)
    declare(flat, purpose: "rental")

    line = line_for(assess, flat)

    assert_equal "G4", line["group"]
    assert_equal "EXEMPT_ASSET_PRINCIPAL", line["status"]
    assert_equal "rental_only_principal", line["reason"]
  end

  test "an asset with no declaration needs classification rather than exemption" do
    house = account(Property.new, name: "House", balance: 300_000)

    line = line_for(assess, house)

    assert_equal "NEEDS_CLASSIFICATION", line["status"]
    assert_nil line["zakat_amount"]
  end

  test "permissible personal-use jewelry is exempt even when not worn recently" do
    ring = account(OtherAsset.new, name: "Wedding set")
    declare(ring, purpose: "personal_use", metal: "gold", metal_form: "jewelry", gross_weight: "30", non_metal_weight: "0",
                  weight_unit: "gram", karat: 21, ownership_percentage: 100)

    line = line_for(assess, ring)

    assert_equal "G5", line["group"]
    assert_equal "EXEMPT_ASSET_PRINCIPAL", line["status"]
    assert_equal "permissible_use_or_lending", line["reason"]
  end

  test "rental jewelry is not exempt" do
    ring = account(OtherAsset.new, name: "Rented jewelry")
    declare(ring, purpose: "rental", metal: "gold", metal_form: "jewelry", gross_weight: "40", non_metal_weight: "0",
                  weight_unit: "classical", karat: 24, ownership_percentage: 100, held_since: ONE_HAWL_AGO)

    line = line_for(assess, ring)

    assert_equal "G1", line["group"]
    assert_not_equal "EXEMPT_ASSET_PRINCIPAL", line["status"]
    assert_equal "CALCULATED_DUE", line["status"]
  end

  test "savings gold in classical units with a completed hawl is due in metal units" do
    coins = gold_savings
    snapshot = assess

    line = line_for(snapshot, coins)
    assert_equal "CALCULATED_DUE", line["status"]
    assert_equal "1.0", line["zakat_amount"]
    assert_equal "mithqal", line["zakat_unit"]
    assert_equal({ "quantity" => "1.0", "unit" => "mithqal" }, snapshot.dig("totals", "due_by_metal", "gold"))
    assert_equal "COMPLETE_FOR_SUPPORTED_SCOPE", snapshot["completeness"]
  end

  test "savings gold held for more than one hawl is deferred, not shown as one year's amount" do
    coins = gold_savings(held_since: TWO_HAWLS_AGO)
    snapshot = assess

    line = line_for(snapshot, coins)
    assert_equal "DEFERRED_HISTORICAL_CALCULATION", line["status"]
    assert_equal "multiple_hawls_elapsed", line["reason"]
    assert_nil line["zakat_amount"]
    assert_nil line.dig("calculation", "hawl")
    assert_empty snapshot.dig("totals", "due_by_metal")
    assert_not snapshot.dig("totals", "any_due")
    assert_equal "BLOCKED_FOR_AFFECTED_GROUPS", snapshot["completeness"]
  end

  test "a joint asset counts only the owner's share" do
    coins = gold_savings(ownership_percentage: 50)

    assert_equal "0.5", line_for(assess, coins)["zakat_amount"]
  end

  test "gram weights convert to mithqal at the policy coefficient" do
    coins = gold_savings(grams_or_mithqal: "85", weight_unit: "gram")

    line = line_for(assess, coins)
    assert_equal "CALCULATED_DUE", line["status"]
    assert_equal "20", BigDecimal(line["calculation"]["classical_quantity"]).to_s("F").sub(/\.0\z/, "")
    assert_equal "0.5", line["zakat_amount"]
    assert_equal "mithqal", line["zakat_unit"]
  end

  test "missing purity, share or held-since date give explicit states" do
    no_purity = gold_savings(name: "A", karat: nil)
    assert_equal "INVALID_OR_INCOMPLETE_DATA", line_for(assess, no_purity)["status"]
    Zakat::AssetProfile.where(account: no_purity).delete_all

    no_share = gold_savings(name: "B", ownership_percentage: nil)
    assert_equal "ownership_share_missing", line_for(assess, no_share)["reason"]
    Zakat::AssetProfile.where(account: no_share).delete_all

    no_date = gold_savings(name: "C", held_since: nil)
    line = line_for(assess, no_date)
    assert_equal "DEFERRED_HISTORICAL_CALCULATION", line["status"]
    assert_nil line["zakat_amount"]
  end

  test "jewelry with no stated non-metal weight is incomplete, not assumed solid" do
    ring = account(OtherAsset.new, name: "Necklace")
    declare(ring, purpose: "savings", metal: "gold", metal_form: "jewelry", gross_weight: "40", weight_unit: "classical",
                  karat: 24, ownership_percentage: 100, held_since: Date.new(2024, 1, 1))

    line = line_for(assess, ring)
    assert_equal "INVALID_OR_INCOMPLETE_DATA", line["status"]
    assert_includes line.dig("evidence", "missing"), "non_metal_weight"
  end

  test "a recorded debt blocks the metal result instead of being ignored" do
    coins = gold_savings
    account(CreditCard.new, name: "Card", balance: 500)

    snapshot = assess
    line = line_for(snapshot, coins)
    assert_equal "DEFERRED_POLICY", line["status"]
    assert_equal "debt_allocation_policy_missing", line["reason"]
    assert_equal 1, snapshot["debts"].size
  end

  test "debt in a disabled liability account still blocks, but is not listed" do
    coins = gold_savings
    card = account(CreditCard.new, name: "Closed card", balance: 500)
    card.update_column(:status, "disabled")

    snapshot = assess
    line = line_for(snapshot, coins)
    assert_equal "DEFERRED_POLICY", line["status"]
    assert_equal "debt_allocation_policy_missing", line["reason"]
    assert_empty snapshot["debts"]
  end

  test "a negative asset balance counts as recorded debt" do
    coins = gold_savings
    account(Depository.new(subtype: "checking"), name: "Overdrawn", balance: -200)

    snapshot = assess
    line = line_for(snapshot, coins)
    assert_equal "DEFERRED_POLICY", line["status"]
    assert_equal "debt_allocation_policy_missing", line["reason"]
    assert_empty snapshot["debts"]
  end

  test "a paid-off liability with no recorded debt during the hawl does not block" do
    coins = gold_savings
    account(CreditCard.new, name: "Paid card", balance: 0)

    assert_equal "CALCULATED_DUE", line_for(assess, coins)["status"]
  end

  test "inherited property later listed for sale is not trade inventory" do
    house = account(Property.new, name: "Inherited house", balance: 200_000)
    declare(house, purpose: "trade", acquisition_method: "inheritance", trade_intention_at_acquisition: false)

    line = line_for(assess, house)
    assert_nil line["group"]
    assert_equal "NEEDS_CLASSIFICATION", line["status"]
    assert_equal "trade_not_acquired_by_own_action", line["reason"]
  end

  test "a personal asset later marked for sale is not trade inventory" do
    car = account(Vehicle.new, name: "Old car", balance: 9_000)
    declare(car, purpose: "trade", acquisition_method: "purchase", trade_intention_at_acquisition: false)

    line = line_for(assess, car)
    assert_nil line["group"]
    assert_equal "trade_intention_not_at_acquisition", line["reason"]
  end

  test "a qualifying trade asset is G2 but deferred until a trade valuation policy exists" do
    plot = account(Property.new(subtype: "plot"), name: "Plot for resale", balance: 80_000)
    declare(plot, purpose: "trade", acquisition_method: "purchase", trade_intention_at_acquisition: true, ownership_percentage: 100)

    line = line_for(assess, plot)
    assert_equal "G2", line["group"]
    assert_equal "DEFERRED_POLICY", line["status"]
    assert_equal "trade_valuation_policy_missing", line["reason"]
    assert_nil line["zakat_amount"]
  end

  test "bank cash cannot be priced without today's metal prices, and is never read as zero" do
    bank = account(Depository.new(subtype: "checking"), name: "Checking", balance: 50_000)

    line = line_for(assess, bank)

    assert_equal "G7", line["group"]
    assert_equal "DEFERRED_POLICY", line["status"]
    assert_equal "metal_price_unavailable", line["reason"]
    assert_nil line["zakat_amount"]
  end

  test "cash is priced only for today: a past date has no metal price" do
    account(Depository.new(subtype: "checking"), name: "Checking", balance: 50_000)

    snapshot = Zakat::Assessor.new(user: @user, as_of: AS_OF, prices: PRICES).call.to_snapshot

    assert_equal "metal_price_unavailable", snapshot["lines"].first["reason"]
  end

  test "the cash nisab is the lower of the gold and silver nisab at today's price" do
    bank = account(Depository.new(subtype: "checking"), name: "Checking", balance: 500, currency: @family.currency)

    line = line_for(assess_cash_today, bank)

    assert_equal "BELOW_NISAB", line["status"]
    assert_equal "595.0", line["calculation"]["nisab"]
  end

  test "cash above the nisab with less than a year of history is not due yet" do
    bank = account(Depository.new(subtype: "checking"), name: "Checking", balance: 5_000, currency: @family.currency)

    line = line_for(assess_cash_today, bank)

    assert_equal "NOT_DUE_YET", line["status"]
    assert_equal "hawl_incomplete", line["reason"]
    assert_nil line["zakat_amount"]
  end

  test "cash held above the nisab for a full hawl owes 2.5%" do
    bank = account(Depository.new(subtype: "checking"), name: "Checking", balance: 5_000, currency: @family.currency)
    bank_balance_on(bank, Date.current - 400, 5_000)

    snapshot = assess_cash_today
    line = line_for(snapshot, bank)

    assert_equal "CALCULATED_DUE", line["status"]
    assert_equal "125.0", line["zakat_amount"]
    assert_equal @family.currency, line["zakat_unit"]
    assert_equal({ "amount" => "125.0", "currency" => @family.currency }, snapshot.dig("totals", "due_cash"))
  end

  test "a drop below the nisab restarts the cash hawl" do
    bank = account(Depository.new(subtype: "checking"), name: "Checking", balance: 5_000, currency: @family.currency)
    bank_balance_on(bank, Date.current - 400, 5_000)
    bank_balance_on(bank, Date.current - 100, 100)
    bank_balance_on(bank, Date.current - 90, 5_000)

    line = line_for(assess_cash_today, bank)

    assert_equal "NOT_DUE_YET", line["status"]
  end

  test "a balance in another currency is converted at today's rate instead of blocking the other cash" do
    bank = account(Depository.new(subtype: "checking"), name: "Checking", balance: 100, currency: @family.currency)
    euro = account(Depository.new(subtype: "savings"), name: "Euro savings", balance: 1_000, currency: "EUR")
    ExchangeRate.stubs(:find_or_fetch_rate).with(from: "EUR", to: @family.currency, date: Date.current).returns(stub(rate: BigDecimal("2")))

    snapshot = assess_cash_today

    assert_equal "NOT_DUE_YET", line_for(snapshot, bank)["status"]
    assert_equal "NOT_DUE_YET", line_for(snapshot, euro)["status"]
  end

  test "a balance whose exchange rate is unknown defers the cash instead of dropping it" do
    account(Depository.new(subtype: "checking"), name: "Checking", balance: 5_000, currency: @family.currency)
    account(Depository.new(subtype: "savings"), name: "Euro savings", balance: 1_000, currency: "EUR")
    ExchangeRate.stubs(:find_or_fetch_rate).returns(nil)

    reasons = assess_cash_today["lines"].select { |l| l["group"] == "G7" }.map { |l| l["reason"] }.uniq

    assert_equal [ "fiat_conversion_policy_missing" ], reasons
  end

  test "recorded debt blocks the cash result until a debt policy exists" do
    account(Depository.new(subtype: "checking"), name: "Checking", balance: 5_000, currency: @family.currency)
    account(CreditCard.new, name: "Card", balance: 300, currency: @family.currency)

    line = assess_cash_today["lines"].find { |l| l["group"] == "G7" }

    assert_equal "DEFERRED_POLICY", line["status"]
    assert_equal "debt_allocation_policy_missing", line["reason"]
  end

  test "crypto and digital gold are out of scope, not zero-liability rulings" do
    wallet = account(Crypto.new(subtype: "wallet"), name: "Wallet")
    token = account(OtherAsset.new, name: "Tokenized gold")
    declare(token, purpose: "savings", metal: "gold", metal_form: "digital")

    snapshot = assess
    assert_equal [ "OUT_OF_SCOPE", nil ], line_for(snapshot, wallet).values_at("status", "zakat_amount")
    assert_equal [ "OUT_OF_SCOPE", "digital_gold" ], line_for(snapshot, token).values_at("status", "reason")
  end

  test "shares bought for trading stay deferred" do
    broker = account(Investment.new(subtype: "brokerage"), name: "Trading account")
    declare(broker, purpose: "trade", acquisition_method: "purchase", trade_intention_at_acquisition: true, ownership_percentage: 100)

    line = line_for(assess, broker)
    assert_equal "DEFERRED_POLICY", line["status"]
    assert_equal "modern_security", line["reason"]
  end

  test "a gold investment account needs metal details instead of being read from its balance" do
    vault = account(Investment.new(subtype: "gold"), name: "Gold vault", balance: 25_000)

    line = line_for(assess, vault)
    assert_equal "NEEDS_CLASSIFICATION", line["status"]
    assert_equal "metal_details_missing", line["reason"]
  end

  test "a money-owed-to-me asset is a receivable that still needs its period-by-period history" do
    owed = account(OtherAsset.new, name: "Rent owed by tenant", balance: 3_000)
    declare(owed, purpose: "receivable")

    line = line_for(assess, owed)
    assert_equal "G6", line["group"]
    assert_equal "DEFERRED_HISTORICAL_CALCULATION", line["status"]
    assert_equal "receivable_history_missing", line["reason"]
  end

  test "a loan liability is listed as debt, never as a receivable" do
    loan = account(Loan.new, name: "Mortgage", balance: 100_000)

    snapshot = assess
    assert_nil line_for(snapshot, loan)
    assert_equal [ loan.id ], snapshot["debts"].map { |d| d["account_id"] }
  end

  test "a keyword in the name suggests details but does not classify" do
    fund = account(OtherAsset.new, name: "Golden Gate Fund")
    bar = account(OtherAsset.new, name: "Gold bar")

    snapshot = assess
    assert_equal "NEEDS_CLASSIFICATION", line_for(snapshot, fund)["status"]
    assert_nil line_for(snapshot, fund).dig("evidence", "metal_hint")
    assert_equal "NEEDS_CLASSIFICATION", line_for(snapshot, bar)["status"]
    assert line_for(snapshot, bar).dig("evidence", "metal_hint")
  end

  test "an investment wrapper is its holdings and cash, never also its balance" do
    snapshot = Zakat::Assessor.new(user: users(:family_admin), as_of: AS_OF).call.to_snapshot
    investment = accounts(:investment)

    parts = snapshot["lines"].select { |l| l["account_id"] == investment.id }
    assert_equal %w[holding investment_cash], parts.map { |l| l["component_kind"] }.uniq.sort
    assert_not parts.any? { |l| l["component_kind"] == "account" }
    assert parts.all? { |l| l["status"] == "DEFERRED_POLICY" }
  end

  test "a metal declaration on an investment account keeps its holdings and cash as deferred lines" do
    admin = users(:family_admin)
    investment = accounts(:investment)
    Zakat::AssetProfile.create!(account: investment, user: admin, purpose: "savings", metal: "gold", metal_form: "bullion",
                                gross_weight: "40", weight_unit: "classical", karat: 24, ownership_percentage: 100, held_since: ONE_HAWL_AGO)

    snapshot = Zakat::Assessor.new(user: admin, as_of: AS_OF).call.to_snapshot
    parts = snapshot["lines"].select { |l| l["account_id"] == investment.id }

    assert_equal %w[holding investment_cash metal_declaration], parts.map { |l| l["component_kind"] }.uniq.sort
    assert_not parts.any? { |l| l["component_kind"] == "account" }
    assert parts.reject { |l| l["component_kind"] == "metal_declaration" }.all? { |l| l["status"] == "DEFERRED_POLICY" }

    declaration = parts.find { |l| l["component_kind"] == "metal_declaration" }
    assert_equal 1, parts.count { |l| l["component_kind"] == "metal_declaration" }
    assert_equal "G1", declaration["group"]
    assert_nil declaration["recorded_value"]
    assert declaration["describable"]
  end

  test "a line the rules leave without a status is shown as incomplete" do
    house = account(Property.new, name: "House", balance: 300_000)
    Zakat::Classifier.any_instance.stubs(:classify).returns(
      Zakat::Classifier::Classification.new(group: nil, status: nil, reason: nil, evidence: {}, metal_line: nil)
    )

    snapshot = assess
    line = line_for(snapshot, house)
    assert_equal "INVALID_OR_INCOMPLETE_DATA", line["status"]
    assert_equal "status_unresolved", line["reason"]
    assert_equal "BLOCKED_FOR_AFFECTED_GROUPS", snapshot["completeness"]
  end

  test "another family member's private accounts are not assessed" do
    private_gold = gold_savings
    other = @family.users.where.not(id: @user.id).first || users(:sso_only)

    snapshot = Zakat::Assessor.new(user: other, as_of: AS_OF).call.to_snapshot
    assert_nil line_for(snapshot, private_gold)
  end

  test "assessing changes no balances, entries or reports" do
    coins = gold_savings
    account(Depository.new, name: "Checking", balance: 1_000)

    before = [ @family.accounts.order(:id).pluck(:id, :balance, :cash_balance), Entry.count, Balance.count ]
    assess
    Zakat::Assessment.record!(user: @user, as_of: AS_OF)
    after = [ @family.accounts.order(:id).pluck(:id, :balance, :cash_balance), Entry.count, Balance.count ]

    assert_equal before, after
    assert coins.reload
  end

  test "a saved obligation stays in its snapshot after the asset is later spent" do
    coins = gold_savings
    saved = Zakat::Assessment.record!(user: @user, as_of: AS_OF)

    Zakat::AssetProfile.where(account: coins).delete_all
    coins.destroy!

    saved.reload
    assert_equal "1.0", saved.snapshot.dig("totals", "due_by_metal", "gold", "quantity")
    assert saved.readonly?
  end

  test "a lot acquired later keeps its own hawl: only the earlier lot is due" do
    earlier = gold_savings(name: "Coins A", grams_or_mithqal: "40", held_since: ONE_HAWL_AGO)
    later = gold_savings(name: "Coins B", grams_or_mithqal: "20", held_since: Date.new(2026, 10, 1))

    snapshot = assess

    assert_equal "CALCULATED_DUE", line_for(snapshot, earlier)["status"]
    assert_equal "1.0", line_for(snapshot, earlier)["zakat_amount"]
    assert_equal "NOT_DUE_YET", line_for(snapshot, later)["status"]
    assert_nil line_for(snapshot, later)["zakat_amount"]
    assert_equal({ "quantity" => "1.0", "unit" => "mithqal" }, snapshot.dig("totals", "due_by_metal", "gold"))
  end

  test "verified gold below nisab beside a lot missing details is undetermined, not below nisab" do
    {
      "weight" => { gross_weight: nil },
      "purity" => { karat: nil },
      "share" => { ownership_percentage: nil },
      "purpose" => { purpose: nil }
    }.each do |missing, overrides|
      verified = gold_savings(name: "Verified coins", grams_or_mithqal: "10")
      incomplete = gold_savings(name: "Coins missing #{missing}", **overrides)

      snapshot = nil
      assert_no_difference [ "Account.count", "Entry.count", "Zakat::AssetProfile.count" ] do
        snapshot = assess
      end

      line = line_for(snapshot, verified)
      assert_equal "INVALID_OR_INCOMPLETE_DATA", line["status"], missing
      assert_equal "nisab_set_incomplete", line["reason"]
      assert_nil line["zakat_amount"]
      assert_equal "10.0", line.dig("calculation", "classical_quantity")
      assert_equal "0.5", line.dig("calculation", "nisab_fraction")
      assert_equal "INVALID_OR_INCOMPLETE_DATA", line_for(snapshot, incomplete)["status"]
      assert_equal "nisab_set_incomplete", snapshot.dig("metal_set", "reason")
      assert_equal "0.5", snapshot.dig("metal_set", "combined_fraction")
      assert_empty snapshot.dig("totals", "due_by_metal")
      assert_equal "BLOCKED_FOR_AFFECTED_GROUPS", snapshot["completeness"]

      Zakat::AssetProfile.where(account: [ verified, incomplete ]).delete_all
      [ verified, incomplete ].each(&:destroy!)
    end
  end

  test "a gold account with no details also leaves a below-nisab verdict undetermined" do
    verified = gold_savings(name: "Verified coins", grams_or_mithqal: "10")
    account(Investment.new(subtype: "gold"), name: "Gold vault", balance: 25_000)

    assert_equal "nisab_set_incomplete", line_for(assess, verified)["reason"]
  end

  test "lots that cannot join the savings set do not withhold the verdict" do
    verified = gold_savings(name: "Verified coins", grams_or_mithqal: "10")
    gold_savings(name: "Trade bars", purpose: "trade", gross_weight: nil)
    gold_savings(name: "Worn necklace", purpose: "personal_use", metal_form: "jewelry", gross_weight: nil)
    account(OtherAsset.new, name: "Gold bar")

    assert_equal "BELOW_NISAB", line_for(assess, verified)["status"]
  end

  test "verified gold at nisab is still calculated beside a lot missing details" do
    coins = gold_savings(name: "Verified coins", grams_or_mithqal: "40")
    gold_savings(name: "Coins missing weight", gross_weight: nil, held_since: Date.new(2026, 1, 1))

    line = line_for(assess, coins)
    assert_equal "CALCULATED_DUE", line["status"]
    assert_equal "1.0", line["zakat_amount"]
  end

  test "a lot whose hawl starts with the set is undetermined when a lot of unknown age is missing details" do
    older = gold_savings(name: "Older coins", grams_or_mithqal: "10", held_since: TWO_HAWLS_AGO)
    newer = gold_savings(name: "Newer coins", grams_or_mithqal: "15", held_since: ONE_HAWL_AGO)
    gold_savings(name: "Coins missing weight", gross_weight: nil, held_since: nil)

    snapshot = assess

    assert_equal "INVALID_OR_INCOMPLETE_DATA", line_for(snapshot, older)["status"]
    assert_equal "hawl_start_undetermined", line_for(snapshot, older)["reason"]
    assert_nil line_for(snapshot, older)["zakat_amount"]
    assert_equal "CALCULATED_DUE", line_for(snapshot, newer)["status"]
    assert_equal "0.375", line_for(snapshot, newer)["zakat_amount"]
  end

  test "repeated assessment of the same records and policy is identical" do
    gold_savings
    account(Depository.new, name: "Checking", balance: 1_000)

    assert_equal assess, assess
  end
end
