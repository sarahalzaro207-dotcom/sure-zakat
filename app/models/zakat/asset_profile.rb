# What a user declares about an existing account for Zakat: the facts Sure
# does not record and the Hanbali rules turn on. One declaration per account
# and user, because purpose is about the asset but the share is the user's.
# Every field is optional; a missing fact surfaces as an explicit status in the
# assessment, never as a default.
module Zakat
  class AssetProfile < ApplicationRecord
    PURPOSES = %w[personal_use operating rental trade savings gratuitous_lending receivable].freeze
    # Purchase and accepting a gift or bequest are acquisition by the owner's
    # own action (S5); inheritance is not.
    ACQUISITION_METHODS = %w[purchase gift_accepted bequest_accepted inheritance other].freeze
    ACTIVE_ACQUISITION_METHODS = %w[purchase gift_accepted bequest_accepted].freeze
    METALS = %w[gold silver].freeze
    METAL_FORMS = %w[jewelry bullion coins other digital].freeze
    WEIGHT_UNITS = %w[gram classical].freeze

    # Account types whose underlying asset can be described here. Cash, crypto
    # and liabilities have fixed treatment in this release.
    DESCRIBABLE_TYPES = %w[Property Vehicle OtherAsset Investment].freeze
    METAL_CAPABLE_TYPES = %w[OtherAsset Investment].freeze

    belongs_to :account
    belongs_to :user

    normalizes :purpose, :acquisition_method, :metal, :metal_form, :weight_unit, with: ->(value) { value.presence }

    validates :purpose, inclusion: { in: PURPOSES }, allow_nil: true
    validates :acquisition_method, inclusion: { in: ACQUISITION_METHODS }, allow_nil: true
    validates :metal, inclusion: { in: METALS }, allow_nil: true
    validates :metal_form, inclusion: { in: METAL_FORMS }, allow_nil: true
    validates :weight_unit, inclusion: { in: WEIGHT_UNITS }, allow_nil: true
    validates :ownership_percentage, numericality: { greater_than: 0, less_than_or_equal_to: 100 }, allow_nil: true
    validates :gross_weight, numericality: { greater_than: 0 }, allow_nil: true
    validates :non_metal_weight, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
    validates :karat, numericality: { greater_than: 0, less_than_or_equal_to: 24 }, allow_nil: true
    validates :fineness, numericality: { greater_than: 0, less_than_or_equal_to: 1 }, allow_nil: true
    validate :non_metal_weight_below_gross
    validate :held_since_not_in_future
    validate :account_type_describable
    validate :metal_only_on_metal_capable_types
    validate :account_accessible_to_user

    def metal?
      metal.present?
    end

    def ownership_fraction
      ownership_percentage && ownership_percentage / 100
    end

    def acquired_by_own_action?
      return nil if acquisition_method.nil? || acquisition_method == "other"

      ACTIVE_ACQUISITION_METHODS.include?(acquisition_method)
    end

    def purity_fraction
      if metal == "gold"
        karat && karat / 24
      elsif metal == "silver"
        fineness
      end
    end

    # Weight of the metal itself, before purity. Jewelry must state its
    # non-metal weight (0 when there is none); it is never assumed.
    def metal_weight
      return nil if gross_weight.nil?
      return gross_weight - non_metal_weight if non_metal_weight
      return gross_weight unless metal_form == "jewelry"

      nil
    end

    def to_snapshot
      attributes.slice(
        "purpose", "acquisition_method", "trade_intention_at_acquisition", "metal", "metal_form", "weight_unit"
      ).merge(
        "ownership_percentage" => ownership_percentage&.to_s("F"),
        "held_since" => held_since&.iso8601,
        "gross_weight" => gross_weight&.to_s("F"),
        "non_metal_weight" => non_metal_weight&.to_s("F"),
        "karat" => karat&.to_s("F"),
        "fineness" => fineness&.to_s("F")
      )
    end

    private
      def non_metal_weight_below_gross
        return unless gross_weight && non_metal_weight
        errors.add(:non_metal_weight, :less_than, count: gross_weight) if non_metal_weight >= gross_weight
      end

      def held_since_not_in_future
        errors.add(:held_since, :invalid) if held_since && held_since > Date.current
      end

      def account_type_describable
        return if account.nil?
        errors.add(:account, :invalid) unless account.accountable_type.in?(DESCRIBABLE_TYPES)
      end

      def metal_only_on_metal_capable_types
        return if account.nil? || !metal?
        errors.add(:metal, :invalid) unless account.accountable_type.in?(METAL_CAPABLE_TYPES)
      end

      def account_accessible_to_user
        return if account.nil? || user.nil?
        errors.add(:account, :invalid) unless account.family_id == user.family_id && user.accessible_accounts.exists?(account.id)
      end
  end
end
