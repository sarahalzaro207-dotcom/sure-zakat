require "test_helper"

class ZakatControllerTest < ActionDispatch::IntegrationTest
  setup do
    Zakat::MetalPrices.any_instance.stubs(:usd_per_gram).returns(nil)
    sign_in @user = users(:family_admin)
    enable_preview!(@user)
  end

  def enable_preview!(user, enabled: true)
    user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => enabled))
  end

  test "redirects users without preview access" do
    enable_preview!(@user, enabled: false)

    get zakat_url

    assert_redirected_to root_path
    assert_match(/preview/i, flash[:alert])
  end

  test "renders the assessment of existing accounts without any AI credentials" do
    get zakat_url

    assert_response :success
    assert_select "h2", text: I18n.t("zakat.result.summary_heading")
    assert_includes response.body, accounts(:depository).name
    assert_includes response.body, I18n.t("zakat.reasons.metal_price_unavailable")
    assert_includes response.body, I18n.t("zakat.result.disclaimer")
  end

  test "offers a visible way to add an asset and to describe a describable one" do
    get zakat_url

    assert_response :success
    assert_select "a[href='#{new_other_asset_path(return_to: zakat_path)}'][data-turbo-frame='modal']", text: /#{I18n.t("zakat.show.add_asset")}/
    assert_select "a[href='#{edit_zakat_asset_profile_path(accounts(:other_asset))}']", text: /#{I18n.t("zakat.result.add_details")}/
  end

  test "with nothing payable and deferred items it never says no Zakat is due" do
    get zakat_url

    assert_response :success
    assert_includes response.body, I18n.t("zakat.result.amount.incomplete")
    assert_not_includes response.body, I18n.t("zakat.result.amount.no_zakat_due")
    assert_not_includes response.body, I18n.t("zakat.verdicts.no_zakat_due.label")
  end

  test "fictitious savings gold: the page shows nisab, hawl, the breakdown and the amount due" do
    travel_to Date.new(2026, 12, 5) do
      coins = @user.family.accounts.create!(owner: @user, name: "Test gold coins (fictitious)", balance: 1, currency: "USD", accountable: OtherAsset.new)
      Zakat::AssetProfile.create!(account: coins, user: @user, purpose: "savings", metal: "gold", metal_form: "coins", gross_weight: "40",
                                  non_metal_weight: "0", weight_unit: "classical", karat: 24, ownership_percentage: 100, held_since: Date.new(2025, 6, 1))
      # Recorded debt would defer metal (no debt policy); this scenario has none.
      @user.family.accounts.where(classification: "liability").update_all(balance: 0)
      Balance.where(account: @user.family.accounts.where(classification: "liability")).delete_all

      get zakat_url

      assert_response :success
      assert_includes response.body, I18n.t("zakat.verdicts.due.label")
      assert_includes response.body, I18n.t("zakat.metal_summary.heading")
      assert_includes response.body, "Test gold coins (fictitious)"
      assert_includes response.body, "1 mithqal"
      assert_includes response.body, I18n.t("zakat.metal_summary.fraction", percentage: "200")
    end
  end

  test "an assessment waiting on details is labelled incomplete, never zero" do
    get zakat_url

    assert_response :success
    assert_includes response.body, I18n.t("zakat.verdicts.incomplete.label")
    assert_not_includes response.body, I18n.t("zakat.verdicts.no_zakat_due.label")
    assert_not_includes response.body, I18n.t("zakat.verdicts.due.label")
  end

  test "calculation details and policy sources stay on the page, collapsed" do
    get zakat_url

    assert_response :success
    assert_select "details:not([open]) summary", text: /#{I18n.t("zakat.result.details_toggle")}/
    assert_select "details:not([open]) summary", text: /#{I18n.t("zakat.result.policy_heading")}/
    assert_includes response.body, I18n.t("zakat.result.disclaimer_short")
    Zakat::Policy::SOURCES.each_value { |source| assert_select "a[href='#{source["url"]}']" }
  end

  test "the nav shows Zakat only to preview users" do
    get root_url
    assert_select "a[href='#{zakat_path}']"

    enable_preview!(@user, enabled: false)
    get root_url
    assert_select "a[href='#{zakat_path}']", count: 0
  end
end
