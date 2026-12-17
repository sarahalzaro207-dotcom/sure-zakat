require "test_helper"

class Zakat::AssessmentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    Zakat::MetalPrices.any_instance.stubs(:usd_per_gram).returns(nil)
    @owner = users(:family_admin)
    @member = users(:family_member)
    [ @owner, @member ].each do |user|
      user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    end
  end

  test "saving creates an immutable snapshot for its creator" do
    sign_in @owner

    assert_difference -> { Zakat::Assessment.where(created_by: @owner).count }, 1 do
      post zakat_assessments_url
    end

    assessment = Zakat::Assessment.where(created_by: @owner).last
    assert_redirected_to zakat_assessment_path(assessment)
    assert_equal "hanbali-limited", assessment.policy_id
    assert_equal Zakat::Policy.current.version, assessment.policy_version
    assert_raises(ActiveRecord::ReadOnlyRecord) { assessment.update!(completeness: "COMPLETE_FOR_SUPPORTED_SCOPE") }

    get zakat_assessment_url(assessment)
    assert_response :success
  end

  test "another member of the same family cannot view or list someone else's assessment" do
    assessment = Zakat::Assessment.record!(user: @owner)
    sign_in @member

    get zakat_assessment_url(assessment)
    assert_response :not_found

    get zakat_assessments_url
    assert_response :success
    assert_select "a[href='#{zakat_assessment_path(assessment)}']", count: 0
  end

  test "the list names the policy instead of showing its internal id" do
    Zakat::Assessment.record!(user: @owner)
    sign_in @owner

    get zakat_assessments_url

    assert_response :success
    assert_includes response.body, I18n.t("zakat.policies.hanbali-limited")
    assert_not_includes response.body, "hanbali-limited"
  end

  test "saved assessments are preview-gated" do
    @owner.update!(preferences: @owner.preferences.merge("preview_features_enabled" => false))
    sign_in @owner

    get zakat_assessments_url

    assert_redirected_to root_path
  end
end
