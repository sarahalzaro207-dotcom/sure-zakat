require "test_helper"

class Zakat::AssetProfileTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @account = accounts(:other_asset)
  end

  def profile(**attributes)
    Zakat::AssetProfile.new(account: @account, user: @user, **attributes)
  end

  test "validates ranges for share, weight and purity" do
    assert profile(ownership_percentage: 100, gross_weight: 1, karat: 24, fineness: 1).valid?

    assert_not profile(ownership_percentage: 0).valid?
    assert_not profile(ownership_percentage: 101).valid?
    assert_not profile(metal: "gold", gross_weight: 0).valid?
    assert_not profile(metal: "gold", karat: 25).valid?
    assert_not profile(metal: "silver", fineness: BigDecimal("1.1")).valid?
    assert_not profile(metal: "gold", gross_weight: 10, non_metal_weight: 10).valid?
    assert_not profile(held_since: Date.current + 1).valid?
  end

  test "metal details only on account types that can hold metal" do
    assert_not Zakat::AssetProfile.new(account: accounts(:vehicle), user: @user, metal: "gold").valid?
    assert Zakat::AssetProfile.new(account: accounts(:vehicle), user: @user, purpose: "personal_use").valid?
  end

  test "cash, crypto and liabilities cannot be described" do
    %i[depository crypto loan].each do |name|
      assert_not Zakat::AssetProfile.new(account: accounts(name), user: @user, purpose: "savings").valid?, name.to_s
    end
  end

  test "a user cannot describe an account outside their reach" do
    outsider = users(:empty)

    assert_not Zakat::AssetProfile.new(account: @account, user: outsider, purpose: "savings").valid?
  end

  test "inheritance is not acquisition by the owner's own action" do
    assert_equal false, profile(acquisition_method: "inheritance").acquired_by_own_action?
    assert_equal true, profile(acquisition_method: "gift_accepted").acquired_by_own_action?
    assert_nil profile(acquisition_method: nil).acquired_by_own_action?
  end

  test "fine weight uses karat over 24 or silver fineness" do
    assert_equal BigDecimal("0.875"), profile(metal: "gold", karat: 21).purity_fraction
    assert_equal BigDecimal("0.925"), profile(metal: "silver", fineness: BigDecimal("0.925")).purity_fraction
  end
end
