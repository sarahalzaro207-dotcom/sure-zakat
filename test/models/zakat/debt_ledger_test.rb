require "test_helper"

class Zakat::DebtLedgerTest < ActiveSupport::TestCase
  setup do
    @ledger = Zakat::DebtLedger.new([ Zakat::DebtLedger::Liability.new(id: "card", amount: BigDecimal("1000"), currency: "USD") ])
  end

  test "one liability split across groups is never deducted above its recognized amount" do
    @ledger.allocate(liability_id: "card", group: "G2", amount: "600")
    @ledger.allocate(liability_id: "card", group: "G6", amount: "400")

    assert_raises(Zakat::DebtLedger::OverAllocationError) do
      @ledger.allocate(liability_id: "card", group: "G2", amount: "1")
    end
    assert_equal BigDecimal("1000"), @ledger.allocated_from("card")
    assert_equal 2, @ledger.allocations.size
  end

  test "a debt in another currency is never deducted without conversion" do
    @ledger.allocate(liability_id: "card", group: "G2", amount: "100")

    assert_raises(Zakat::DebtLedger::CurrencyMismatchError) { @ledger.allocated_to("G2", currency: "EUR") }
  end
end
