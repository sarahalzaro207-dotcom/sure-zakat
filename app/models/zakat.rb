# Limited Hanbali Zakat assessment (preview). The calculation is deliberately
# narrow: it reads existing Sure records, classifies each underlying asset, and
# produces a number only where the asset's facts and every policy it depends on
# are documented. Everything else keeps an explicit status instead of a zero.
module Zakat
  def self.table_name_prefix
    "zakat_"
  end

  # Item statuses. Distinct in the domain, persisted snapshots and the UI.
  STATUSES = %w[
    CALCULATED_DUE
    EXEMPT_ASSET_PRINCIPAL
    NOT_DUE_YET
    BELOW_NISAB
    ACCRUED_PAYMENT_DEFERRED
    DEFERRED_POLICY
    DEFERRED_HISTORICAL_CALCULATION
    NEEDS_CLASSIFICATION
    INVALID_OR_INCOMPLETE_DATA
    OUT_OF_SCOPE
  ].freeze

  COMPLETENESS_STATES = %w[
    COMPLETE_FOR_SUPPORTED_SCOPE
    PARTIAL_WITH_DEFERRED_ITEMS
    BLOCKED_FOR_AFFECTED_GROUPS
  ].freeze

  # G1 savings metal, G2 trade assets, G3 personal/operating principal,
  # G4 rental principal, G5 permissible personal-use jewelry, G6 receivables,
  # G7 cash and bank balances.
  GROUPS = %w[G1 G2 G3 G4 G5 G6 G7].freeze

  # Groups whose items can carry an amount once their policies are documented;
  # an unresolved item here blocks the assessment rather than merely deferring it.
  ASSESSABLE_GROUPS = %w[G1 G2 G6 G7].freeze
end
