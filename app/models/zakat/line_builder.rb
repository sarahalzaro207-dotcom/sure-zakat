# Reads the existing records a user may assess -- the accounts that count in
# their own finances, as Sure already scopes them -- and expands each account
# wrapper into non-overlapping underlying components. Read-only.
module Zakat
  class LineBuilder
    Component = Data.define(:key, :account, :holding, :kind, :name, :recorded_value, :currency)

    attr_reader :user

    def initialize(user, profiles: {})
      @user = user
      @profiles = profiles
    end

    def asset_components
      accounts("asset").flat_map { |account| components_for(account) }
    end

    # The debts listed on the page: visible liability accounts.
    def liability_accounts
      accounts("liability")
    end

    # Every record that may show debt, for detection only: liability accounts
    # including disabled ones, and asset accounts with a negative balance
    # (an overdrawn account is money owed).
    def debt_accounts
      liabilities = finance_scope.historical.where(classification: "liability").to_a
      overdrawn = finance_scope.historical.where(classification: "asset").where("accounts.balance < 0").to_a
      liabilities + overdrawn
    end

    private
      def finance_scope
        Account.where(id: user.finance_accounts.select(:id))
      end

      def accounts(classification)
        finance_scope.visible
                     .where(classification: classification)
                     .includes(:accountable)
                     .order(:name, :id)
                     .to_a
      end

      # An investment account is its holdings plus its cash, never also its
      # balance. Holdings and cash are always listed; a gold account, or one
      # the user describes as physical metal, adds the metal declaration as a
      # separate line with no recorded value, so nothing is counted twice.
      def components_for(account)
        return [ account_component(account) ] unless account.accountable_type == "Investment"

        holdings = account.current_holdings.includes(:security).to_a
        return [ account_component(account) ] if holdings.empty?

        parts = holdings.map do |holding|
          Component.new(key: "#{account.id}:holding:#{holding.id}", account: account, holding: holding, kind: :holding,
                        name: holding.name, recorded_value: holding.amount, currency: holding.currency)
        end

        if account.cash_balance.to_d.nonzero?
          parts << Component.new(key: "#{account.id}:cash", account: account, holding: nil, kind: :investment_cash,
                                 name: account.name, recorded_value: account.cash_balance, currency: account.currency)
        end

        if account.subtype == "gold" || @profiles[account.id]&.metal?
          parts << Component.new(key: "#{account.id}:metal", account: account, holding: nil, kind: :metal_declaration,
                                 name: account.name, recorded_value: nil, currency: account.currency)
        end

        parts
      end

      def account_component(account)
        Component.new(key: account.id, account: account, holding: nil, kind: :account,
                      name: account.name, recorded_value: account.balance, currency: account.currency)
      end
  end
end
