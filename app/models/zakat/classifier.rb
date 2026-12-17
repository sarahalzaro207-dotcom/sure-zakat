# Scope and group classification of one underlying asset component, from the
# Sure record and the user's declaration. Pure: it reads only what it is given.
#
# The order follows the specification: out-of-scope and deferred products
# first, then physical metal, receivables, trade, rental and personal use.
# Anything not proven falls to NEEDS_CLASSIFICATION or
# INVALID_OR_INCOMPLETE_DATA -- never to an exemption or a zero.
module Zakat
  class Classifier
    Classification = Data.define(:group, :status, :reason, :evidence, :metal_line) do
      def pending?
        status.nil?
      end
    end

    # A name may suggest metal details are worth adding; it never classifies.
    METAL_NAME_HINT = /\b(gold|silver|jewel\w*|bullion)\b|ذهب|فضة|حلي/i

    RESTRICTED_DEPOSITORY_SUBTYPES = %w[hsa].freeze
    MODERN_DEPOSIT_SUBTYPES = %w[cd money_market].freeze

    attr_reader :policy

    def initialize(policy: Policy.current)
      @policy = policy
    end

    def classify(component, profile)
      account = component.account

      case account.accountable_type
      when "Crypto"
        result(nil, "OUT_OF_SCOPE", "cryptocurrency")
      when "Depository"
        deferred_depository(account)
      when "Investment"
        investment(component, profile)
      when "Property", "Vehicle"
        tangible(profile, account)
      when "OtherAsset"
        profile&.metal? ? metal(profile, account) : tangible(profile, account)
      else
        result(nil, "NEEDS_CLASSIFICATION", "unsupported_account_type")
      end
    end

    private
      def deferred_depository(account)
        reason = if account.subtype.in?(RESTRICTED_DEPOSITORY_SUBTYPES)
          "restricted_medical_savings"
        elsif account.subtype.in?(MODERN_DEPOSIT_SUBTYPES)
          "modern_deposit_product"
        else
          "fiat_cash"
        end
        return result("G7", nil, nil) if reason == "fiat_cash" && policy.fiat_policy == "lowest_nisab"

        result(nil, "DEFERRED_POLICY", reason)
      end

      # The wrapper is not the asset: holdings and cash are classified on their
      # own, and the user's metal declaration is classified as that metal.
      def investment(component, profile)
        case component.kind
        when :holding
          sub_class = component.holding.security&.asset_sub_class
          return result(nil, "OUT_OF_SCOPE", "cryptocurrency") if sub_class == "cryptocurrency"

          result(nil, "DEFERRED_POLICY", "modern_security")
        when :investment_cash
          result(nil, "DEFERRED_POLICY", "fiat_cash")
        when :metal_declaration
          return metal(profile, component.account) if profile&.metal?

          result(nil, "NEEDS_CLASSIFICATION", "metal_details_missing")
        else
          return metal(profile, component.account) if profile&.metal?
          return result(nil, "NEEDS_CLASSIFICATION", "metal_details_missing") if component.account.subtype == "gold"
          return result(nil, "DEFERRED_POLICY", "retirement_product") if retirement?(component.account)

          result(nil, "DEFERRED_POLICY", "modern_security")
        end
      end

      def retirement?(account)
        Investment::SUBTYPES.dig(account.subtype, :tax_treatment).in?(%i[tax_deferred tax_exempt]) ||
          account.subtype.in?(%w[pension retirement])
      end

      def tangible(profile, account)
        evidence = {}
        evidence["metal_hint"] = true if account.accountable_type == "OtherAsset" && account.name.to_s.match?(METAL_NAME_HINT)

        purpose = profile&.purpose
        return result(nil, "NEEDS_CLASSIFICATION", "purpose_missing", evidence) if purpose.nil?

        evidence["purpose"] = purpose
        case purpose
        when "personal_use", "operating"
          result("G3", "EXEMPT_ASSET_PRINCIPAL", "personal_or_operating_use", evidence)
        when "rental"
          result("G4", "EXEMPT_ASSET_PRINCIPAL", "rental_only_principal", evidence)
        when "trade"
          trade(profile, evidence)
        when "receivable"
          return result(nil, "NEEDS_CLASSIFICATION", "purpose_not_applicable", evidence) unless account.accountable_type == "OtherAsset"

          result("G6", nil, nil, evidence)
        else
          result(nil, "NEEDS_CLASSIFICATION", "purpose_not_applicable", evidence)
        end
      end

      # Trade inventory only when acquired by the owner's own action with trade
      # intention at that time (S5). Inherited property, or a personal asset the
      # owner later decides to sell, is not trade inventory (S6).
      def trade(profile, evidence, metal_form: nil)
        own_action = profile.acquired_by_own_action?
        intention = profile.trade_intention_at_acquisition
        evidence = evidence.merge("acquisition_method" => profile.acquisition_method, "trade_intention_at_acquisition" => intention)

        return result(nil, "INVALID_OR_INCOMPLETE_DATA", "trade_conditions_unknown", evidence) if own_action.nil? || intention.nil?
        return result(nil, "NEEDS_CLASSIFICATION", "trade_not_acquired_by_own_action", evidence) unless own_action

        unless intention
          # Jewelry later designated for trade has a dedicated rule (S15) that
          # this release does not implement; it is deferred, not reclassified.
          return result(nil, "DEFERRED_POLICY", "jewelry_trade_transition_unresolved", evidence) if metal_form == "jewelry"

          return result(nil, "NEEDS_CLASSIFICATION", "trade_intention_not_at_acquisition", evidence)
        end

        return result("G2", "DEFERRED_POLICY", "metal_trade_valuation_policy_missing", evidence) if metal_form

        result("G2", nil, nil, evidence)
      end

      def metal(profile, account)
        evidence = { "metal" => profile.metal, "metal_form" => profile.metal_form }
        return result(nil, "OUT_OF_SCOPE", "digital_gold", evidence) if profile.metal_form == "digital"

        missing = missing_metal_facts(profile)
        return result(nil, "INVALID_OR_INCOMPLETE_DATA", "metal_details_incomplete", evidence.merge("missing" => missing)) if missing.any?

        evidence["purpose"] = profile.purpose
        case profile.purpose
        when "personal_use", "gratuitous_lending"
          return result(nil, "NEEDS_CLASSIFICATION", "personal_use_requires_jewelry", evidence) unless profile.metal_form == "jewelry"

          result("G5", "EXEMPT_ASSET_PRINCIPAL", "permissible_use_or_lending", evidence)
        when "savings", "rental"
          return result("G1", "INVALID_OR_INCOMPLETE_DATA", "ownership_share_missing", evidence) if profile.ownership_fraction.nil?

          fine = profile.metal_weight * profile.purity_fraction * profile.ownership_fraction
          line = Calculator::MetalLine.new(key: account.id, metal: profile.metal, fine_quantity: fine, unit: profile.weight_unit, held_since: profile.held_since)
          Classification.new(group: "G1", status: nil, reason: nil, evidence: evidence, metal_line: line)
        when "trade"
          trade(profile, evidence, metal_form: profile.metal_form)
        else
          result(nil, "NEEDS_CLASSIFICATION", "purpose_not_applicable", evidence)
        end
      end

      def missing_metal_facts(profile)
        missing = []
        missing << "metal_form" if profile.metal_form.nil?
        missing << "gross_weight" if profile.gross_weight.nil?
        missing << "weight_unit" if profile.weight_unit.nil?
        missing << "purity" if profile.purity_fraction.nil?
        missing << "non_metal_weight" if profile.gross_weight && profile.metal_weight.nil?
        missing << "purpose" if profile.purpose.nil?
        missing
      end

      def result(group, status, reason, evidence = {})
        Classification.new(group: group, status: status, reason: reason, evidence: evidence, metal_line: nil)
      end
  end
end
