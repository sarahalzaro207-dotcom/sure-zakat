require "test_helper"

class ZakatHelperTest < ActionView::TestCase
  test "policy and calendar ids are shown as translated labels" do
    assert_equal I18n.t("zakat.policies.hanbali-limited"), zakat_policy_label("hanbali-limited")
    assert_equal I18n.t("zakat.calendar_methods.islamic-tabular-civil"), zakat_calendar_label("islamic-tabular-civil")
    assert_equal I18n.t("zakat.policies.unknown"), zakat_policy_label("not-a-policy")
    assert_equal I18n.t("zakat.calendar_methods.unknown"), zakat_calendar_label("not-a-calendar")
  end

  def snapshot_with(lines, completeness:, any_due: false)
    { "lines" => lines, "completeness" => completeness, "totals" => { "any_due" => any_due }, "metal_set" => {}, "policy" => {} }
  end

  test "the verdict separates due, no Zakat due, incomplete and deferred" do
    assert_equal "due", zakat_verdict(snapshot_with([ { "status" => "CALCULATED_DUE" } ], completeness: "COMPLETE_FOR_SUPPORTED_SCOPE", any_due: true))
    assert_equal "no_zakat_due", zakat_verdict(snapshot_with([ { "status" => "BELOW_NISAB" } ], completeness: "COMPLETE_FOR_SUPPORTED_SCOPE"))
    assert_equal "incomplete", zakat_verdict(snapshot_with([ { "status" => "NEEDS_CLASSIFICATION" }, { "status" => "DEFERRED_POLICY" } ], completeness: "BLOCKED_FOR_AFFECTED_GROUPS"))
    assert_equal "deferred", zakat_verdict(snapshot_with([ { "status" => "DEFERRED_POLICY" } ], completeness: "PARTIAL_WITH_DEFERRED_ITEMS"))
    assert_equal "incomplete", zakat_verdict(snapshot_with([], completeness: "COMPLETE_FOR_SUPPORTED_SCOPE"))
  end

  test "the metal summary reads nisab, totals and hawl from the snapshot without recalculating" do
    line = { "name" => "Coins", "group" => "G1", "status" => "CALCULATED_DUE", "declaration" => { "metal" => "gold" },
             "calculation" => { "classical_quantity" => "40.0", "classical_unit" => "mithqal", "nisab_fraction" => "2.0" } }
    snapshot = snapshot_with([ line, { "group" => nil, "status" => "DEFERRED_POLICY" } ], completeness: "COMPLETE_FOR_SUPPORTED_SCOPE", any_due: true)
    snapshot["policy"] = { "gold_nisab_mithqal" => "20.0", "silver_nisab_dirham" => "200.0" }
    snapshot["metal_set"] = { "combined_fraction" => "2.0", "hawl_start_on" => "2025-06-01" }

    summary = zakat_metal_summary(snapshot)

    assert_equal BigDecimal("40"), summary[:totals]["gold"]["quantity"]
    assert_equal "met", summary[:nisab_state]
    assert_equal "met", summary[:hawl_state]
    assert_equal [ line ], summary[:lines]
    assert_nil zakat_metal_summary(snapshot_with([ { "group" => nil, "status" => "DEFERRED_POLICY" } ], completeness: "PARTIAL_WITH_DEFERRED_ITEMS"))
  end

  test "below nisab makes the hawl not applicable" do
    line = { "group" => "G1", "status" => "BELOW_NISAB", "declaration" => { "metal" => "silver" },
             "calculation" => { "classical_quantity" => "100.0", "classical_unit" => "dirham" } }
    snapshot = snapshot_with([ line ], completeness: "COMPLETE_FOR_SUPPORTED_SCOPE")
    snapshot["metal_set"] = { "combined_fraction" => "0.5" }

    summary = zakat_metal_summary(snapshot)
    assert_equal "not_met", summary[:nisab_state]
    assert_equal "not_applicable", summary[:hawl_state]
  end

  def metal_summary_for(lines, fraction:, hawl_start_on: nil)
    snapshot = snapshot_with(lines, completeness: "COMPLETE_FOR_SUPPORTED_SCOPE", any_due: lines.any? { |l| l["status"] == "CALCULATED_DUE" })
    snapshot["policy"] = { "gold_nisab_mithqal" => "20.0", "silver_nisab_dirham" => "200.0" }
    snapshot["metal_set"] = { "combined_fraction" => fraction, "hawl_start_on" => hawl_start_on }
    zakat_metal_summary(snapshot)
  end

  def metal_line(status, quantity, metal: "gold")
    { "group" => "G1", "status" => status, "declaration" => { "metal" => metal },
      "calculation" => { "classical_quantity" => quantity, "classical_unit" => metal == "gold" ? "mithqal" : "dirham" } }
  end

  def rendered_texts(html)
    Nokogiri::HTML.fragment(html).css("p").map { |p| p.text.squish }
  end

  test "due lots beside lots not yet due make the hawl partially complete, not complete" do
    lots = [ metal_line("CALCULATED_DUE", "40.0"), metal_line("NOT_DUE_YET", "20.0") ]
    summary = metal_summary_for(lots, fraction: "3.0", hawl_start_on: "2025-06-01")

    assert_equal "partial", summary[:hawl_state]
    assert_equal "met", metal_summary_for([ metal_line("CALCULATED_DUE", "40.0") ], fraction: "2.0")[:hawl_state]
    assert_equal "partial", metal_summary_for([ metal_line("CALCULATED_DUE", "40.0"), metal_line("DEFERRED_HISTORICAL_CALCULATION", "20.0") ], fraction: "3.0")[:hawl_state]

    html = render(partial: "zakat/metal_summary", locals: { summary: summary })
    assert_includes html, I18n.t("zakat.metal_summary.hawl_states.partial")
    assert_not_includes rendered_texts(html), I18n.t("zakat.metal_summary.hawl_states.met")
    assert_includes html, I18n.t("zakat.metal_summary.hawl_start_earliest", date: I18n.l(Date.new(2025, 6, 1), format: :long))
  end

  test "a figure beside its threshold is never rounded onto or across it" do
    assert_equal "99.99995", zakat_threshold_figure(BigDecimal("99.99995"), 100, precision: 2)
    assert_equal "100", zakat_threshold_figure(BigDecimal("100"), 100, precision: 2)
    assert_equal "100.00005", zakat_threshold_figure(BigDecimal("100.00005"), 100, precision: 2)
    assert_equal "99.999995", zakat_threshold_figure(BigDecimal("99.999995"), 100, precision: 2)
    assert_equal "50", zakat_threshold_figure(BigDecimal("50"), 100, precision: 2)
    assert_equal "33.33", zakat_threshold_figure(BigDecimal(1) / 3 * 100, 100, precision: 2)
    assert_equal "99.9999999999", zakat_threshold_figure(BigDecimal("99.99999999999999"), 100, precision: 2)
    assert_equal "100.0000000001", zakat_threshold_figure(BigDecimal("100.00000000000001"), 100, precision: 2)
  end

  test "an eligible quantity is never shown as nisab, or as more than is held" do
    assert_equal "19.9999 mithqal", zakat_quantity_beside_nisab("19.99999", "mithqal", "20.0")
    assert_equal "20 mithqal", zakat_quantity_beside_nisab("20", "mithqal", "20.0")
    assert_equal "20.00001 mithqal", zakat_quantity_beside_nisab("20.00001", "mithqal", "20.0")
    assert_equal "199.9999 classical dirham", zakat_quantity_beside_nisab("199.99999", "dirham", "200.0")
    assert_equal "9.9999 mithqal", zakat_quantity_beside_nisab("9.99999", "mithqal", "20.0")
  end

  test "the metal summary never shows a below-nisab set as 100% or exactly nisab" do
    {
      [ metal_line("BELOW_NISAB", "19.99999") ] => [ "0.9999995", "99.99995%", "19.9999 mithqal" ],
      [ metal_line("BELOW_NISAB", "199.99999", metal: "silver") ] => [ "0.99999995", "99.999995%", "199.9999 classical dirham" ],
      [ metal_line("BELOW_NISAB", "9.99999"), metal_line("BELOW_NISAB", "100", metal: "silver") ] => [ "0.9999995", "99.99995%", "9.9999 mithqal" ]
    }.each do |lines, (fraction, percent, quantity)|
      html = render(partial: "zakat/metal_summary", locals: { summary: metal_summary_for(lines, fraction: fraction) })

      assert_includes html, percent
      assert_includes html, quantity
      assert_not_includes rendered_texts(html), "100%"
      assert_includes html, I18n.t("zakat.metal_summary.nisab_states.not_met")
      assert_includes html, %(aria-label="#{I18n.t("zakat.metal_summary.fraction", percentage: percent.delete("%"))}")
    end

    html = render(partial: "zakat/metal_summary", locals: { summary: metal_summary_for([ metal_line("NOT_DUE_YET", "20.00001") ], fraction: "1.0000005") })
    assert_includes html, "100.00005%"
    assert_includes html, "20.00001 mithqal"
  end

  test "a set left undetermined by missing details shows only verified progress, never below nisab" do
    lots = [ metal_line("INVALID_OR_INCOMPLETE_DATA", "10.0") ]
    snapshot = snapshot_with(lots, completeness: "BLOCKED_FOR_AFFECTED_GROUPS")
    snapshot["policy"] = { "gold_nisab_mithqal" => "20.0", "silver_nisab_dirham" => "200.0" }
    snapshot["metal_set"] = { "status" => "INVALID_OR_INCOMPLETE_DATA", "reason" => "nisab_set_incomplete", "combined_fraction" => "0.5" }

    summary = zakat_metal_summary(snapshot)
    assert summary[:verified_only]
    assert_equal "unknown", summary[:nisab_state]
    assert_equal "unknown", summary[:hawl_state]

    texts = rendered_texts(render(partial: "zakat/metal_summary", locals: { summary: summary }))
    assert_includes texts, I18n.t("zakat.metal_summary.eligible_verified")
    assert_includes texts, I18n.t("zakat.metal_summary.fraction_verified", percentage: "50")
    assert_includes texts, I18n.t("zakat.metal_summary.nisab_states.unknown")
    assert_not_includes texts, I18n.t("zakat.metal_summary.nisab_states.not_met")
    assert_not_includes texts, I18n.t("zakat.metal_summary.hawl_states.not_applicable")
  end

  test "a lot whose hawl is unknown is not reported as not yet due" do
    lots = [ metal_line("NOT_DUE_YET", "20.0"), metal_line("INVALID_OR_INCOMPLETE_DATA", "10.0") ]

    assert_equal "unknown", metal_summary_for(lots, fraction: "1.5")[:hawl_state]
    assert_equal "not_met", metal_summary_for([ metal_line("NOT_DUE_YET", "20.0") ], fraction: "1.0")[:hawl_state]
  end

  test "a lot's quantity and share of nisab are never rounded onto nisab" do
    calculation = { "classical_quantity" => "19.99999", "classical_unit" => "mithqal", "nisab_fraction" => "0.9999995" }

    assert_equal "19.9999 mithqal", zakat_lot_quantity(calculation)
    assert_equal "199.9999 classical dirham", zakat_lot_quantity({ "classical_quantity" => "199.99999", "classical_unit" => "dirham" })
    assert_equal "99.99995", zakat_nisab_percentage(calculation["nisab_fraction"])
    assert_includes zakat_line_measure("calculation" => calculation), "19.9999 mithqal"
  end

  test "a line's hawl names its calendar without the internal method id" do
    hawl = Zakat::Hawl.period_from(Date.new(2026, 6, 1)).to_snapshot
    line = { "name" => "Gold coins", "account_type" => "OtherAsset", "group" => "G1", "status" => "NOT_DUE_YET",
             "reason" => "hawl_incomplete", "calculation" => { "hawl" => hawl } }

    html = render(partial: "zakat/line", locals: { line: line })

    assert_includes html, I18n.t("zakat.calendar_methods.islamic-tabular-civil")
    assert_not_includes html, "islamic-tabular-civil"
  end
end
