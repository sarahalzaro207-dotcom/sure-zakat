require "test_helper"

# Simulated: Qaf is answered by WebMock. These tests prove the page's handling
# of Qaf's documented responses, not that the real API is reachable.
class Zakat::SourcesControllerTest < ActionDispatch::IntegrationTest
  SEARCH_URL = "https://api.qaf.ai/v1/search".freeze
  KEY = "qaf_sk_test_not_a_real_key".freeze

  PASSAGE = {
    "id" => "d9335f69-e54b-59ae-a78c-50db734b8d50",
    "title" => "Kashshaf al-Qina — al-Buhuti, vol. 2, p. 234",
    "url" => "https://qaf.ai/passages/d9335f69-e54b-59ae-a78c-50db734b8d50",
    "turathUrl" => "https://app.turath.io/book/21660?print_page=2%2C234",
    "text" => "ولا زكاة في الحلي المباح المعد للاستعمال",
    "pages" => [ { "vol" => "2", "page" => 234 } ],
    "book" => { "id" => "31f522f9-b85c-5c78-a8ff-dc48ebce183c", "title" => "Kashshaf al-Qina", "titleArabic" => "كشاف القناع" },
    "author" => { "id" => 423, "name" => "al-Buhuti", "nameArabic" => "البهوتي" },
    "versionId" => 21660,
    "sequenceNumber" => 4929
  }.freeze

  setup do
    Zakat::MetalPrices.any_instance.stubs(:usd_per_gram).returns(nil)
    sign_in @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
  end

  def stub_search(status: 200, body: { "results" => [ PASSAGE ] }, headers: {})
    stub_request(:post, SEARCH_URL).to_return(status: status, body: body.to_json,
                                              headers: { "Content-Type" => "application/json" }.merge(headers))
  end

  def search(params = {})
    with_env_overrides(QAF_API_KEY: KEY) do
      post zakat_sources_url, params: { qaf_query: "زكاة الحلي", genre: "hanbali-fiqh" }.merge(params)
    end
  end

  test "shows retrieved passages verbatim with their source, labelled as references" do
    stub_search

    search

    assert_response :success
    assert_select "turbo-frame#zakat_sources_results"
    assert_includes response.body, PASSAGE["text"]
    assert_includes response.body, "كشاف القناع"
    assert_includes response.body, "البهوتي"
    assert_includes response.body, I18n.t("zakat.sources.pages_with_volume", volume: "2", pages: "234")
    assert_includes response.body, I18n.t("zakat.sources.retrieved_notice")
    assert_select "a[href='#{PASSAGE["url"]}'][target='_blank'][rel='noopener noreferrer']"
    assert_select "blockquote[lang='ar'][dir='rtl']"
  end

  test "sends the chosen genre, falls back to Hanbali fiqh for an unknown one, and never shows the key" do
    stub_search

    search(genre: "not-a-genre")

    assert_requested(:post, SEARCH_URL) { |request| JSON.parse(request.body).dig("filters", "genres") == [ "hanbali-fiqh" ] }
    assert_not_includes response.body, KEY
  end

  test "an English question is sent with English book names; an Arabic one with Arabic" do
    stub_search

    search(qaf_query: "zakat on gold jewelry")
    assert_requested(:post, SEARCH_URL) { |request| JSON.parse(request.body)["locale"] == "en" }

    search(qaf_query: "نصاب الذهب")
    assert_requested(:post, SEARCH_URL) { |request| JSON.parse(request.body)["locale"] == "ar" }
  end

  test "no passages found is said plainly" do
    stub_search(body: { "results" => [] })

    search

    assert_includes response.body, I18n.t("zakat.sources.empty")
    assert_not_includes response.body, I18n.t("zakat.sources.retrieved_notice")
  end

  test "a blank question is not sent to Qaf" do
    search(qaf_query: "   ")

    assert_includes response.body, I18n.t("zakat.sources.errors.blank_query")
    assert_not_requested :post, SEARCH_URL
  end

  test "rejected key, rate limit and outage each get their own message" do
    stub_search(status: 401, body: { "code" => "UNAUTHORIZED", "status" => 401, "message" => "Invalid API key." })
    search
    assert_includes response.body, I18n.t("zakat.sources.errors.unauthorized")

    stub_search(status: 429, headers: { "Retry-After" => "23" },
                body: { "code" => "RATE_LIMITED", "status" => 429, "message" => "Too many requests.", "data" => { "retryAfter" => 23, "reason" => "minute" } })
    search(qaf_query: "نصاب الفضة")
    assert_includes response.body, ERB::Util.html_escape(I18n.t("zakat.sources.errors.rate_limited.minute", seconds: 23))

    stub_request(:post, SEARCH_URL).to_timeout
    search(qaf_query: "الحول")
    assert_includes response.body, I18n.t("zakat.sources.errors.unavailable")
  end

  test "without a key the dashboard explains the search is off and offers no form" do
    with_env_overrides(QAF_API_KEY: nil) { get zakat_url }

    assert_response :success
    assert_includes response.body, I18n.t("zakat.sources.errors.not_configured")
    assert_select "form[action='#{zakat_sources_path}']", count: 0
  end

  test "with a key the dashboard shows the search form without exposing the key" do
    with_env_overrides(QAF_API_KEY: KEY) { get zakat_url }

    assert_select "form[action='#{zakat_sources_path}'][data-turbo-frame='zakat_sources_results'] textarea[name='qaf_query']"
    assert_not_includes response.body, KEY
  end

  test "searching changes no assessment data" do
    stub_search

    assert_no_difference [ "Zakat::AssetProfile.count", "Zakat::Assessment.count", "Account.count" ] do
      search
    end
  end

  test "is preview-gated" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => false))

    search

    assert_redirected_to root_path
    assert_not_requested :post, SEARCH_URL
  end
end
