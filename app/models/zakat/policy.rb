# An immutable, versioned Hanbali policy bundle. Every value that is an
# application choice rather than an identified textual rule stays nil until the
# project adopts and sources it; a nil dependency blocks only the calculations
# that need it. Assessments persist the id and version they ran under.
module Zakat
  Policy = Data.define(
    :id,
    :version,
    :madhhab,
    :rate,
    :gold_nisab_mithqal,
    :silver_nisab_dirham,
    :grams_per_mithqal,
    :grams_per_dirham,
    :gold_silver_fractional_aggregation,
    :trade_valuation,
    :fiat_policy,
    :debt_allocation,
    :historical_receivables,
    :metal_settlement,
    :calendar,
    :display_scale,
    :sources
  ) do
    def gram_conversion_for(metal)
      metal.to_s == "gold" ? grams_per_mithqal : grams_per_dirham
    end

    def nisab_for(metal)
      metal.to_s == "gold" ? gold_nisab_mithqal : silver_nisab_dirham
    end

    def classical_unit_for(metal)
      metal.to_s == "gold" ? "mithqal" : "dirham"
    end

    def to_snapshot
      {
        "id" => id,
        "version" => version,
        "madhhab" => madhhab,
        "rate" => rate.to_s("F"),
        "gold_nisab_mithqal" => gold_nisab_mithqal.to_s("F"),
        "silver_nisab_dirham" => silver_nisab_dirham.to_s("F"),
        "grams_per_mithqal" => grams_per_mithqal&.to_s("F"),
        "grams_per_dirham" => grams_per_dirham&.to_s("F"),
        "gold_silver_fractional_aggregation" => gold_silver_fractional_aggregation,
        "trade_valuation" => trade_valuation,
        "fiat_policy" => fiat_policy,
        "debt_allocation" => debt_allocation,
        "historical_receivables" => historical_receivables,
        "metal_settlement" => metal_settlement,
        "calendar" => calendar::METHOD,
        "sources" => sources
      }
    end
  end

  class Policy
    # Source pointers from the Hanbali research brief (paraphrased topics, not
    # quotations). Verify the passage before changing the rule it supports.
    SOURCES = {
      "S1" => { "title" => "Kashshaf al-Qina: acquired wealth, hawl and trade profits", "url" => "https://www.islamweb.net/ar/library/content/16/1596/" },
      "S2" => { "title" => "Kashshaf al-Qina: fractional gold/silver aggregation", "url" => "https://www.islamweb.net/ar/library/content/16/1724/" },
      "S3" => { "title" => "Kashshaf al-Qina: permissible jewelry for use or lending", "url" => "https://islamweb.net/ar/library/content/16/1725/" },
      "S4" => { "title" => "Kashshaf al-Qina: jewelry for savings, rental and other purposes", "url" => "https://islamweb.net/ar/library/content/16/1727/" },
      "S5" => { "title" => "Sharh Muntaha al-Iradat: acquisition and intention conditions for trade", "url" => "https://islamweb.net/ar/library/content/21/817/" },
      "S6" => { "title" => "Sharh Muntaha al-Iradat: changing trade and personal-use intentions", "url" => "https://islamweb.net/ar/library/content/21/818/" },
      "S7" => { "title" => "Sharh Muntaha al-Iradat: valuation favorable to recipients", "url" => "https://islamweb.net/ar/library/content/21/819/" },
      "S8" => { "title" => "Sharh Muntaha al-Iradat: equipment intended for sale versus use", "url" => "https://www.islamweb.com/ar/library/content/21/824/" },
      "S9" => { "title" => "Kashshaf al-Qina: receivables, rent and ownership under contract", "url" => "https://islamweb.net/ar/library/content/16/1582/" },
      "S10" => { "title" => "Kashshaf al-Qina: insolvent, delaying, deferred and denied debts", "url" => "https://islamweb.net/ar/library/content/16/1587/" },
      "S11" => { "title" => "Kashshaf al-Qina: liabilities and their effect", "url" => "https://www.islamweb.com/ar/library/content/16/1594/" },
      "S12" => { "title" => "Sharh Muntaha al-Iradat: personal-use property and debt allocation", "url" => "https://www.islamweb.com/ar/library/content/21/723/" },
      "S13" => { "title" => "Kashshaf al-Qina: established obligation and later loss", "url" => "https://islamweb.net/ar/library/content/16/1608/" },
      "S14" => { "title" => "Kashshaf al-Qina: general obligation and ability to pay", "url" => "https://islamweb.net/ar/library/content/16/1606/" },
      "S15" => { "title" => "Kashshaf al-Qina: jewelry trade-intention exception", "url" => "https://islamweb.net/ar/library/content/16/1741/" },
      "S16" => { "title" => "Contemporary metric nisab: 20 mithqal = 85 g gold, 200 dirham = 595 g silver (IslamWeb fatwa on the nisab in grams)", "url" => "https://www.islamweb.net/ar/fatwa/2055/" }
    }.freeze

    # The policy this release ships. Rate and classical nisab are textual.
    # Gram coefficients follow the widely used metric nisab (S16): 85 g of
    # gold and 595 g of silver, so 4.25 g per mithqal and 2.975 g per dirham.
    # Cash is measured against the lower of the gold and silver nisab, priced
    # on the assessment day (S7: valuation favourable to the recipients).
    # Trade valuation, debt allocation, historical receivables and fiat
    # settlement of metal are still unresolved.
    HANBALI_V1 = new(
      id: "hanbali-limited",
      version: "2026.12-v3",
      madhhab: "hanbali",
      rate: BigDecimal("0.025"),
      gold_nisab_mithqal: BigDecimal("20"),
      silver_nisab_dirham: BigDecimal("200"),
      grams_per_mithqal: BigDecimal("4.25"),
      grams_per_dirham: BigDecimal("2.975"),
      gold_silver_fractional_aggregation: true,
      trade_valuation: nil,
      fiat_policy: "lowest_nisab",
      debt_allocation: nil,
      historical_receivables: nil,
      metal_settlement: nil,
      calendar: Zakat::HijriCalendar,
      # Display only: results keep full precision; this rounds what is shown.
      display_scale: 4,
      sources: SOURCES
    )

    def self.current
      HANBALI_V1
    end
  end
end
