# Runs one assessment for one user as of one date: snapshot the user's
# authorized records, classify each underlying component, apply the policy's
# calculations where everything they need is known, and return a result whose
# #to_snapshot is the single shape the page and saved assessments render.
#
# Read-only: it never writes balances, holdings, entries or reports.
module Zakat
  class Assessor
    Result = Data.define(:snapshot) do
      def completeness = snapshot["completeness"]
      def lines = snapshot["lines"]
      def to_snapshot = snapshot
    end

    # Components the user's declaration describes.
    DECLARED_KINDS = %i[account metal_declaration].freeze

    attr_reader :user, :as_of, :policy

    # How far back cash history is read to find the start of the hawl.
    CASH_HISTORY_DAYS = 800

    def initialize(user:, as_of: Date.current, policy: Policy.current, prices: MetalPrices.new)
      @prices = prices
      @user = user
      @as_of = as_of
      @policy = policy
      @calculator = Calculator.new(policy: policy)
      @classifier = Classifier.new(policy: policy)
    end

    def call
      profiles = AssetProfile.where(user: user).index_by(&:account_id)
      builder = LineBuilder.new(user, profiles: profiles)
      components = builder.asset_components
      liabilities = builder.liability_accounts
      debt_accounts = builder.debt_accounts

      lines = components.map do |component|
        profile = component.kind.in?(DECLARED_KINDS) ? profiles[component.account.id] : nil
        build_line(component, profile, @classifier.classify(component, profile))
      end

      metal_outcome = apply_metal_set(lines, debt_accounts, profiles)
      apply_trade_set(lines, liabilities)
      cash_outcome = apply_cash_set(lines, debt_accounts)
      apply_receivables(lines)
      mark_unresolved(lines)

      Result.new(snapshot: {
        "assessed_on" => as_of.iso8601,
        "owner" => { "id" => user.id, "name" => user.display_name },
        "policy" => policy.to_snapshot,
        "completeness" => completeness_for(lines),
        "lines" => lines.map { |line| line.except(:metal_line) },
        "debts" => liabilities.map { |account| debt_line(account) },
        "metal_set" => metal_outcome.to_snapshot,
        "totals" => totals_for(lines, metal_outcome, cash_outcome)
      })
    end

    private
      def build_line(component, profile, classification)
        account = component.account
        {
          "key" => component.key.to_s,
          "account_id" => account.id,
          "holding_id" => component.holding&.id,
          "name" => component.name,
          "account_type" => account.accountable_type,
          "subtype" => account.subtype,
          "component_kind" => component.kind.to_s,
          "group" => classification.group,
          "status" => classification.status,
          "reason" => classification.reason,
          "evidence" => classification.evidence,
          "recorded_value" => component.recorded_value&.to_d&.to_s("F"),
          "currency" => component.currency,
          "ownership_percentage" => profile&.ownership_percentage&.to_s("F"),
          "describable" => component.kind.in?(DECLARED_KINDS) && account.accountable_type.in?(AssetProfile::DESCRIBABLE_TYPES),
          "declaration" => profile&.to_snapshot,
          "calculation" => nil,
          # Zakat on this item, in zakat_unit. Nil until a rule evaluates it.
          "zakat_amount" => classification.status == "EXEMPT_ASSET_PRINCIPAL" ? "0" : nil,
          "zakat_unit" => classification.status == "EXEMPT_ASSET_PRINCIPAL" ? component.currency : nil,
          metal_line: classification.metal_line
        }
      end

      def apply_metal_set(lines, debt_accounts, profiles)
        pending = lines.select { |l| l["group"] == "G1" && l["status"].nil? }
        metal_lines = pending.map { |l| l[:metal_line] }
        earliest = metal_lines.filter_map(&:held_since).min
        unresolved_since = unresolved_metal_lots(lines, profiles).map { |line| profiles[line["account_id"]]&.held_since }

        outcome = @calculator.metal_set(lines: metal_lines, as_of: as_of, debt_recorded: debt_recorded?(debt_accounts, since: earliest),
                                        unresolved_since: unresolved_since)

        pending.each do |line|
          line_outcome = outcome.lines.fetch(line[:metal_line].key)
          line["status"] = line_outcome.status
          line["reason"] = line_outcome.reason
          line["calculation"] = line_outcome.to_snapshot
          if line_outcome.status == "CALCULATED_DUE"
            line["zakat_amount"] = line_outcome.due_quantity.to_s("F")
            line["zakat_unit"] = line_outcome.classical_unit
          end
        end

        outcome
      end

      # Lots that may belong to the gold and silver set but cannot be measured
      # yet: a declared metal with incomplete details, or a gold account with no
      # details at all. A name alone never makes a lot metal. Not counted here:
      # metal declared for trade, which follows the trade rules (its
      # aggregation with savings metal is an unresolved policy), and jewelry
      # for personal use or lending, which is exempt whatever its weight.
      def unresolved_metal_lots(lines, profiles)
        lines.select do |line|
          next false unless line["status"].in?(%w[INVALID_OR_INCOMPLETE_DATA NEEDS_CLASSIFICATION])
          next false unless line["group"].nil? || line["group"] == "G1"
          next false unless line["component_kind"].in?(DECLARED_KINDS.map(&:to_s))

          profile = profiles[line["account_id"]]
          next line["reason"] == "metal_details_missing" unless profile&.metal?

          profile.metal_form != "digital" && profile.purpose != "trade" &&
            !(profile.purpose.in?(%w[personal_use gratuitous_lending]) && profile.metal_form == "jewelry")
        end
      end

      # Non-metal trade lines. The shipped policy has no trade valuation, so
      # they are deferred; a documented policy would let the calculator value
      # them. Their hawl history is not recorded in Sure, so none is passed.
      def apply_trade_set(lines, liabilities)
        pending = lines.select { |l| l["group"] == "G2" && l["status"].nil? }
        return if pending.empty?

        ledger = DebtLedger.new(liabilities.select { |a| a.balance.to_d.positive? }.map { |a| DebtLedger::Liability.new(id: a.id, amount: a.balance.to_d, currency: a.currency) })
        trade_lines = pending.map do |line|
          fraction = line["ownership_percentage"] && BigDecimal(line["ownership_percentage"]) / 100
          Calculator::TradeLine.new(key: line["key"], value: line["recorded_value"] && BigDecimal(line["recorded_value"]), currency: line["currency"], ownership_fraction: fraction)
        end

        outcome = @calculator.trade_set(lines: trade_lines, hawl_start_on: nil, as_of: as_of, debt_ledger: ledger)
        pending.each do |line|
          line["status"] = outcome.status
          line["reason"] = outcome.reason
          line["calculation"] = outcome.to_snapshot
        end
      end

      # Cash and bank balances, against the lower of the gold and silver nisab
      # in money at today's price. The source keeps no price history, so only
      # an assessment for today can be priced; any other date is deferred.
      def apply_cash_set(lines, debt_accounts)
        pending = lines.select { |l| l["group"] == "G7" && l["status"].nil? }
        return if pending.empty?

        currency = user.family.currency
        nisab = cash_nisab(currency)
        if nisab.nil?
          pending.each do |line|
            line["status"] = "DEFERRED_POLICY"
            line["reason"] = "metal_price_unavailable"
          end
          return
        end

        # Balances in another currency are converted at today's rate. A rate
        # that cannot be had leaves the line in its own currency, which the
        # calculator defers rather than guessing.
        rates = Hash.new { |hash, from| hash[from] = rate_to(currency, from) }
        cash_lines = pending.map do |l|
          rate = rates[l["currency"]]
          value = l["recorded_value"] && BigDecimal(l["recorded_value"])
          if rate && value
            Calculator::CashLine.new(key: l["key"], value: value * rate, currency: currency)
          else
            Calculator::CashLine.new(key: l["key"], value: value, currency: l["currency"])
          end
        end
        today_total = cash_lines.sum(BigDecimal("0")) { |l| l.value || 0 }
        outcome = @calculator.cash_set(lines: cash_lines, nisab: nisab, currency: currency, as_of: as_of,
                                       points: cash_points(pending.map { |l| l["account_id"] }.uniq, nisab, today_total, rates),
                                       debt_recorded: debt_recorded?(debt_accounts, since: nil))
        snapshot = outcome.to_snapshot.merge("nisab" => nisab.to_s("F"), "nisab_currency" => currency)
        pending.each do |line|
          line["status"] = outcome.status
          line["reason"] = outcome.reason
          line["calculation"] = snapshot
        end
        if outcome.status == "CALCULATED_DUE"
          pending.each do |line|
            line["zakat_amount"] = (BigDecimal(line["recorded_value"]) * policy.rate).to_s("F")
            line["zakat_unit"] = currency
          end
        end
        outcome
      end

      # The lower of the two metal nisabs, in the family currency.
      def cash_nisab(currency)
        return unless as_of == Date.current

        per_gram = @prices.usd_per_gram
        return if per_gram.nil?

        usd = %w[gold silver].map do |metal|
          grams = policy.gram_conversion_for(metal)
          return nil if grams.nil?

          policy.nisab_for(metal) * grams * per_gram.fetch(metal)
        end.min

        rate = rate_to(currency, "USD")
        rate && usd * rate
      end

      # Total cash over nisab, day by day, from the recorded balances. Today's
      # nisab is used for the whole history because past prices are not kept.
      def cash_points(account_ids, nisab, today_total, rates)
        rows = Balance.where(account_id: account_ids, date: (as_of - CASH_HISTORY_DAYS)..(as_of - 1)).pluck(:date, :balance, :currency)
        daily = Hash.new(BigDecimal("0"))
        rows.each do |date, balance, from|
          rate = rates[from]
          daily[date] += balance * rate if rate
        end
        daily.map { |date, total| [ date, total / nisab ] } + [ [ as_of, today_total / nisab ] ]
      end

      # How many units of `to` one unit of `from` is worth today; nil when no rate is known.
      def rate_to(to, from)
        return BigDecimal("1") if from == to

        ExchangeRate.find_or_fetch_rate(from: from, to: to, date: as_of)&.rate&.to_d
      end

      # Receivables recorded as other assets: classified, never valued here. A
      # fiat receivable waits on the fiat policy; any receivable needs its
      # period-by-period history (Calculator#receivable), which Sure does not
      # record, so it is never computed from today's balance.
      def apply_receivables(lines)
        lines.select { |l| l["group"] == "G6" && l["status"].nil? }.each do |line|
          if policy.fiat_policy.nil? && !line["currency"].to_s.upcase.in?(%w[XAU XAG])
            line["status"] = "DEFERRED_POLICY"
            line["reason"] = "fiat_policy_missing"
          else
            line["status"] = "DEFERRED_HISTORICAL_CALCULATION"
            line["reason"] = "receivable_history_missing"
          end
        end
      end

      # Debt recorded in Sure now, or at any point since the earliest hawl
      # start this assessment relies on, including in disabled liability
      # accounts and as a negative asset balance. Debt outside Sure cannot be
      # known.
      def debt_recorded?(debt_accounts, since:)
        debt_accounts.any? do |account|
          next account.balance.to_d.negative? if account.classification == "asset"

          account.balance.to_d.positive? ||
            (since.present? && account.balances.where(date: since..).where("balance > 0").exists?)
        end
      end

      # No line may leave the assessment without a status.
      def mark_unresolved(lines)
        lines.select { |line| line["status"].nil? }.each do |line|
          line["status"] = "INVALID_OR_INCOMPLETE_DATA"
          line["reason"] = "status_unresolved"
        end
      end

      def debt_line(account)
        {
          "account_id" => account.id,
          "name" => account.name,
          "account_type" => account.accountable_type,
          "recorded_value" => account.balance.to_d.to_s("F"),
          "currency" => account.currency,
          "applied" => false
        }
      end

      def completeness_for(lines)
        blocked = lines.any? do |line|
          line["status"].in?(%w[NEEDS_CLASSIFICATION INVALID_OR_INCOMPLETE_DATA]) ||
            (line["group"].in?(ASSESSABLE_GROUPS) && line["status"].in?(%w[DEFERRED_POLICY DEFERRED_HISTORICAL_CALCULATION]))
        end
        return "BLOCKED_FOR_AFFECTED_GROUPS" if blocked

        deferred = lines.any? { |line| line["status"].in?(%w[DEFERRED_POLICY DEFERRED_HISTORICAL_CALCULATION OUT_OF_SCOPE ACCRUED_PAYMENT_DEFERRED]) }
        deferred ? "PARTIAL_WITH_DEFERRED_ITEMS" : "COMPLETE_FOR_SUPPORTED_SCOPE"
      end

      # Metal obligations stay in metal units; nothing is summed across units
      # and no currency total is produced without a settlement policy.
      def totals_for(lines, metal_outcome, cash_outcome)
        {
          "due_cash" => (cash_outcome&.status == "CALCULATED_DUE" ? { "amount" => cash_outcome.due.to_s("F"), "currency" => user.family.currency } : nil),
          "due_by_metal" => metal_outcome.due_by_metal.to_h { |metal, quantity| [ metal, { "quantity" => quantity.to_s("F"), "unit" => policy.classical_unit_for(metal) } ] },
          "status_counts" => lines.group_by { |l| l["status"] }.transform_values(&:size),
          "any_due" => lines.any? { |l| l["status"] == "CALCULATED_DUE" }
        }
      end
  end
end
