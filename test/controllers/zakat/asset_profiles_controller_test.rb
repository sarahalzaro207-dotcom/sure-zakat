require "test_helper"

class Zakat::AssetProfilesControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
    @account = accounts(:other_asset)
  end

  test "edit renders the metal fields for an other asset" do
    get edit_zakat_asset_profile_url(@account)

    assert_response :success
    assert_select "select[name='zakat_asset_profile[metal]']"
  end

  test "update stores the declaration without touching the account" do
    balance_before = @account.balance

    patch zakat_asset_profile_url(@account), params: { zakat_asset_profile: {
      purpose: "savings", metal: "gold", metal_form: "bullion", gross_weight: "40", weight_unit: "classical",
      karat: "24", ownership_percentage: "100", held_since: "2024-01-01", trade_intention_at_acquisition: ""
    } }

    assert_redirected_to zakat_path
    profile = Zakat::AssetProfile.find_by!(account: @account, user: @user)
    assert_equal "gold", profile.metal
    assert_nil profile.trade_intention_at_acquisition
    assert_equal balance_before, @account.reload.balance
  end

  test "invalid values re-render the form" do
    patch zakat_asset_profile_url(@account), params: { zakat_asset_profile: { karat: "30", metal: "gold" } }

    assert_response :unprocessable_entity
  end

  test "a zero ownership share is rejected with a visible error and nothing is saved" do
    assert_no_difference -> { Zakat::AssetProfile.count } do
      patch zakat_asset_profile_url(@account), params: { zakat_asset_profile: {
        purpose: "savings", metal: "gold", metal_form: "bullion", gross_weight: "40", weight_unit: "classical",
        karat: "24", ownership_percentage: "0", held_since: "2025-06-01", trade_intention_at_acquisition: ""
      } }
    end

    assert_response :unprocessable_entity
    message = Zakat::AssetProfile.new(ownership_percentage: 0).tap(&:validate).errors.full_messages_for(:ownership_percentage).first
    assert_equal 2, response.body.scan(ERB::Util.html_escape(message)).size, "error shown at the top and beside Save details"
    assert_select "input[name='zakat_asset_profile[ownership_percentage]'][min='0.0001']"
  end

  test "a new profile does not assume a full ownership share" do
    get edit_zakat_asset_profile_url(@account)

    assert_select "input[name='zakat_asset_profile[ownership_percentage]']:not([value])"
  end

  test "metal fields are ignored for a vehicle" do
    patch zakat_asset_profile_url(accounts(:vehicle)), params: { zakat_asset_profile: { purpose: "personal_use", metal: "gold" } }

    profile = Zakat::AssetProfile.find_by!(account: accounts(:vehicle), user: @user)
    assert_nil profile.metal
  end

  test "a shared account excluded from the user's finances cannot be described" do
    member = users(:family_member)
    member.update!(preferences: (member.preferences || {}).merge("preview_features_enabled" => true))
    AccountShare.where(account: @account, user: member).delete_all
    AccountShare.create!(account: @account, user: member, permission: "read_only", include_in_finances: false)
    sign_in member

    get edit_zakat_asset_profile_url(@account)

    assert_response :not_found
  end

  test "cash accounts cannot be described" do
    get edit_zakat_asset_profile_url(accounts(:depository))

    assert_response :not_found
  end
end
