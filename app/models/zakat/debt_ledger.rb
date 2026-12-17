# One traceable allocation of recognized deductible debt per owner and
# assessment. A liability can be split across groups but never deducted above
# its recognized amount, and amounts in different currencies never meet.
module Zakat
  class DebtLedger
    class OverAllocationError < StandardError; end
    class CurrencyMismatchError < StandardError; end

    Liability = Data.define(:id, :amount, :currency)
    Allocation = Data.define(:liability_id, :group, :amount, :currency)

    attr_reader :allocations

    def initialize(liabilities = [])
      @liabilities = liabilities.index_by(&:id)
      @allocations = []
    end

    def liabilities
      @liabilities.values
    end

    def allocate(liability_id:, group:, amount:)
      liability = @liabilities.fetch(liability_id)
      amount = BigDecimal(amount.to_s)

      if allocated_from(liability_id) + amount > liability.amount
        raise OverAllocationError, "liability #{liability_id} would be allocated above its recognized amount #{liability.amount.to_s('F')}"
      end

      allocation = Allocation.new(liability_id: liability_id, group: group, amount: amount, currency: liability.currency)
      @allocations << allocation
      allocation
    end

    def allocated_from(liability_id)
      @allocations.select { |a| a.liability_id == liability_id }.sum(BigDecimal("0"), &:amount)
    end

    def allocated_to(group, currency:)
      group_allocations = @allocations.select { |a| a.group == group }
      if (other = group_allocations.find { |a| a.currency != currency })
        raise CurrencyMismatchError, "#{other.currency} debt cannot be deducted from a #{currency} base without a conversion policy"
      end

      group_allocations.sum(BigDecimal("0"), &:amount)
    end

    def unallocated?
      liabilities.any? { |l| allocated_from(l.id) < l.amount }
    end
  end
end
