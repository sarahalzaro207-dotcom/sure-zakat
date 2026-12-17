module ZakatHelper
  # Visual buckets for the result page. Domain statuses stay distinct; the page
  # only groups them so a reader sees what was calculated, what is exempt
  # principal, and what still waits on details or policy.
  ZAKAT_DISPLAY_SECTIONS = {
    "calculated" => %w[CALCULATED_DUE NOT_DUE_YET BELOW_NISAB],
    "exempt" => %w[EXEMPT_ASSET_PRINCIPAL],
    "needs_details" => %w[NEEDS_CLASSIFICATION INVALID_OR_INCOMPLETE_DATA],
    "deferred" => %w[DEFERRED_POLICY DEFERRED_HISTORICAL_CALCULATION ACCRUED_PAYMENT_DEFERRED],
    "out_of_scope" => %w[OUT_OF_SCOPE]
  }.freeze

  ZAKAT_STATUS_TONES = {
    "CALCULATED_DUE" => :amber,
    "EXEMPT_ASSET_PRINCIPAL" => :green,
    "NOT_DUE_YET" => :indigo,
    "BELOW_NISAB" => :gray,
    "ACCRUED_PAYMENT_DEFERRED" => :violet,
    "DEFERRED_POLICY" => :violet,
    "DEFERRED_HISTORICAL_CALCULATION" => :violet,
    "NEEDS_CLASSIFICATION" => :red,
    "INVALID_OR_INCOMPLETE_DATA" => :red,
    "OUT_OF_SCOPE" => :gray
  }.freeze

  ZAKAT_VERDICT_TONES = {
    "due" => :amber,
    "no_zakat_due" => :green,
    "incomplete" => :red,
    "deferred" => :violet
  }.freeze

  ZAKAT_VERDICT_ICONS = {
    "due" => "circle-alert",
    "no_zakat_due" => "circle-check",
    "incomplete" => "circle-help",
    "deferred" => "clock"
  }.freeze

  # Missing details are the user's to fix; deferred and unsupported items wait
  # on the release, so they get a different mark.
  ZAKAT_ATTENTION_ICONS = {
    "missing" => { icon: "circle-alert", color: "destructive" },
    "deferred" => { icon: "clock", color: "info" },
    "unsupported" => { icon: "circle-minus", color: "default" }
  }.freeze

  # The one outcome the page states, read from the snapshot. "No Zakat due"
  # only when every supported asset was assessed; anything waiting on details
  # or policy is said to be incomplete or deferred, never zero.
  def zakat_verdict(snapshot)
    lines = snapshot.fetch("lines", [])
    return "due" if snapshot.dig("totals", "any_due")
    return "incomplete" if lines.empty? || lines.any? { |line| line["status"].in?(ZAKAT_DISPLAY_SECTIONS["needs_details"]) }
    return "no_zakat_due" if snapshot["completeness"] == "COMPLETE_FOR_SUPPORTED_SCOPE"

    "deferred"
  end

  # The gold and silver (G1) set as the calculator left it in the snapshot:
  # nisab, eligible quantities by metal, whether nisab and hawl are met, and
  # each line's contribution. Nil when no line is in the set.
  def zakat_metal_summary(snapshot)
    lines = snapshot.fetch("lines", []).select { |line| line["group"] == "G1" }
    return if lines.empty?

    policy = snapshot["policy"] || {}
    fraction = snapshot.dig("metal_set", "combined_fraction")
    statuses = lines.map { |line| line["status"] }

    totals = Hash.new { |hash, metal| hash[metal] = { "quantity" => BigDecimal("0"), "unit" => nil } }
    lines.each do |line|
      calculation = line["calculation"] || {}
      next if calculation["classical_quantity"].blank?

      total = totals[line.dig("declaration", "metal")]
      total["quantity"] += BigDecimal(calculation["classical_quantity"])
      total["unit"] = calculation["classical_unit"]
    end

    # Below nisab with lots still missing details, the fraction covers only the
    # verified metal and the verdict is undetermined.
    verified_only = snapshot.dig("metal_set", "reason") == "nisab_set_incomplete"
    nisab_state = if fraction.nil? || verified_only then "unknown" elsif BigDecimal(fraction) >= 1 then "met" else "not_met" end
    # Each lot keeps its own hawl, so the set's hawl is complete only when every
    # lot in it is due; due lots beside lots not yet due or unresolved are
    # partial. A lot whose hawl is unknown is never reported as "not yet".
    hawl_state = if statuses.include?("CALCULATED_DUE")
      statuses.all?("CALCULATED_DUE") ? "met" : "partial"
    elsif nisab_state == "not_met" then "not_applicable"
    elsif statuses.all?("NOT_DUE_YET") then "not_met"
    else "unknown"
    end

    {
      gold_nisab: policy["gold_nisab_mithqal"],
      silver_nisab: policy["silver_nisab_dirham"],
      totals: totals.to_h,
      fraction: fraction,
      verified_only: verified_only,
      nisab_state: nisab_state,
      hawl_state: hawl_state,
      hawl_start_on: snapshot.dig("metal_set", "hawl_start_on"),
      lines: lines
    }
  end

  def zakat_lines_by_section(snapshot)
    ZAKAT_DISPLAY_SECTIONS.transform_values do |statuses|
      snapshot.fetch("lines", []).select { |line| line["status"].in?(statuses) }
    end
  end

  def zakat_status_pill(status)
    render DS::Pill.new(label: t("zakat.statuses.#{status}"), tone: ZAKAT_STATUS_TONES.fetch(status, :gray))
  end

  def zakat_reason(reason)
    return if reason.blank?

    t("zakat.reasons.#{reason}")
  end

  def zakat_group_label(group)
    return t("zakat.groups.none") if group.blank?

    t("zakat.groups.#{group}")
  end

  # Metal quantities keep full precision in the snapshot; the page rounds to
  # the policy's display scale and drops trailing zeros.
  def zakat_quantity(value, unit, scale: Zakat::Policy.current.display_scale)
    return if value.blank?

    rounded = BigDecimal(value).round(scale, BigDecimal::ROUND_HALF_UP)
    "#{number_with_precision(rounded, precision: scale, strip_insignificant_zeros: true)} #{t("zakat.units.#{unit}", default: unit)}"
  end

  # A figure shown beside the threshold it is tested against (a percentage of
  # nisab, or a quantity beside its nisab). Rounding for display must never put
  # the figure on, or across, the threshold when the exact value is not there:
  # when it would, the exact value is shown instead, cut at max_precision on
  # its own side of the threshold.
  def zakat_threshold_figure(value, threshold, precision:, mode: BigDecimal::ROUND_HALF_UP, max_precision: 10)
    value = BigDecimal(value.to_s)
    threshold = BigDecimal(threshold.to_s)
    side = value <=> threshold

    shown = value.round(precision, mode)
    if side.nonzero? && (shown <=> threshold) != side
      precision = max_precision
      shown = value.round(precision, side.negative? ? BigDecimal::ROUND_DOWN : BigDecimal::ROUND_UP)
    end

    number_with_precision(shown, precision: precision, strip_insignificant_zeros: true)
  end

  # Eligible metal beside its nisab. Rounded down, so a displayed quantity is
  # never more than the metal held (two just-under halves of a mixed set do not
  # read as exactly nisab), and never shown as exactly nisab when it is not.
  def zakat_quantity_beside_nisab(value, unit, nisab, scale: Zakat::Policy.current.display_scale)
    return zakat_quantity(value, unit, scale: scale) if nisab.blank?

    figure = zakat_threshold_figure(value, nisab, precision: scale, mode: BigDecimal::ROUND_DOWN)
    "#{figure} #{t("zakat.units.#{unit}", default: unit)}"
  end

  # A lot's pure quantity beside the nisab of its metal, and its share of nisab,
  # formatted like the summary so neither reads as exactly nisab when it is not.
  def zakat_lot_quantity(calculation, policy: Zakat::Policy.current)
    unit = calculation["classical_unit"]
    nisab = unit == "dirham" ? policy.silver_nisab_dirham : policy.gold_nisab_mithqal
    zakat_quantity_beside_nisab(calculation["classical_quantity"], unit, nisab)
  end

  def zakat_nisab_percentage(fraction)
    zakat_threshold_figure(BigDecimal(fraction.to_s) * 100, 100, precision: 2)
  end

  def zakat_money(value, currency)
    return if value.blank? || currency.blank?

    Money.new(BigDecimal(value), currency).format
  rescue StandardError
    "#{value} #{currency}"
  end

  # An exempt line's zero is in its account currency; a due line's amount is in
  # metal units.
  def zakat_line_amount(line)
    return if line["zakat_amount"].nil?

    if line["zakat_unit"].in?(%w[mithqal dirham gram])
      zakat_quantity(line["zakat_amount"], line["zakat_unit"])
    else
      zakat_money(line["zakat_amount"], line["zakat_unit"])
    end
  end

  # The sources a snapshot cites, with titles and links from the code's
  # register rather than from stored JSON.
  # What a row shows beside its name: the owner's pure metal where the
  # calculator measured it, otherwise the value recorded in Sure.
  def zakat_line_measure(line)
    calculation = line["calculation"] || {}
    if calculation["classical_quantity"].present?
      t("zakat.metal_summary.pure_quantity", quantity: zakat_lot_quantity(calculation))
    else
      zakat_money(line["recorded_value"], line["currency"])
    end
  end

  def zakat_policy_sources(policy_snapshot)
    (policy_snapshot["sources"] || {}).keys.filter_map do |key|
      [ key, Zakat::Policy::SOURCES[key] ] if Zakat::Policy::SOURCES.key?(key)
    end
  end

  def zakat_policy_label(policy_id)
    t("zakat.policies.#{policy_id}", default: t("zakat.policies.unknown"))
  end

  def zakat_calendar_label(calendar_method)
    t("zakat.calendar_methods.#{calendar_method}", default: t("zakat.calendar_methods.unknown"))
  end

  # The message for a failed Qaf search: a symbol from the controller, or a
  # Provider::Qaf::SearchError carrying Qaf's failure_code.
  def zakat_source_error_message(error)
    return t("zakat.sources.errors.#{error}") if error.is_a?(Symbol)

    case error.failure_code
    when :rate_limited
      reason = error.rate_limit_reason.in?(%w[minute week invalid_keys]) ? error.rate_limit_reason : "minute"
      t("zakat.sources.errors.rate_limited.#{reason}", seconds: error.retry_after || 60)
    when :not_configured, :unauthorized, :forbidden, :invalid_request
      t("zakat.sources.errors.#{error.failure_code}")
    else
      t("zakat.sources.errors.unavailable")
    end
  end

  # "vol. 4, p. 233-234" from a passage's pages, as Qaf lists them.
  def zakat_source_pages(passage)
    pages = passage.pages.select { |page| page["page"].present? }
    return if pages.empty?

    vol = pages.first["vol"]
    range = [ pages.first["page"], pages.last["page"] ].uniq.join("–")
    vol.present? ? t("zakat.sources.pages_with_volume", volume: vol, pages: range) : t("zakat.sources.pages", pages: range)
  end

  def zakat_hijri(hijri)
    return if hijri.blank?

    year, month, day = hijri.split("-").map(&:to_i)
    t("zakat.hijri_date", day: day, month: t("zakat.hijri_months.m#{month}"), year: year)
  end
end
