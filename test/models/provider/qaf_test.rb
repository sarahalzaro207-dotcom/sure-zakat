require "test_helper"

# Simulated: every request is answered by WebMock with payloads shaped like
# Qaf's documented responses. Nothing here reaches the real Qaf API.
class Provider::QafTest < ActiveSupport::TestCase
  SEARCH_URL = "https://api.qaf.ai/v1/search".freeze
  KEY = "qaf_sk_test_not_a_real_key".freeze

  PASSAGE = {
    "id" => "d9335f69-e54b-59ae-a78c-50db734b8d50",
    "title" => "Kashshaf al-Qina — al-Buhuti, vol. 2, p. 234",
    "url" => "https://qaf.ai/passages/d9335f69-e54b-59ae-a78c-50db734b8d50",
    "turathUrl" => "https://app.turath.io/book/21660?print_page=2%2C234",
    "text" => "ولا زكاة في الحلي المباح المعد للاستعمال",
    "pages" => [ { "vol" => "2", "page" => 234 }, { "vol" => "2", "page" => 235 } ],
    "book" => { "id" => "31f522f9-b85c-5c78-a8ff-dc48ebce183c", "title" => "Kashshaf al-Qina", "titleArabic" => "كشاف القناع" },
    "author" => { "id" => 423, "name" => "al-Buhuti", "nameArabic" => "البهوتي" },
    "versionId" => 21660,
    "sequenceNumber" => 4929
  }.freeze

  def provider(key: KEY)
    Provider::Qaf.new(api_key: key)
  end

  def stub_search(status: 200, body: { "results" => [ PASSAGE ] }, headers: {})
    stub_request(:post, SEARCH_URL).to_return(
      status: status, body: body.to_json, headers: { "Content-Type" => "application/json", "X-Request-Id" => "req-123" }.merge(headers)
    )
  end

  test "searches with the key as a bearer token and returns passages as Qaf sent them" do
    stub_search

    response = provider.search(query: "زكاة الحلي", genres: %w[hanbali-fiqh], locale: "ar", limit: 5)

    assert response.success?
    passage = response.data.first
    assert_equal PASSAGE["text"], passage.text
    assert_equal "كشاف القناع", passage.book_title_arabic
    assert_equal "al-Buhuti", passage.author_name
    assert_equal [ { "vol" => "2", "page" => 234 }, { "vol" => "2", "page" => 235 } ], passage.pages
    assert_equal PASSAGE["url"], passage.url
    assert_equal PASSAGE["turathUrl"], passage.turath_url

    assert_requested(:post, SEARCH_URL) do |request|
      body = JSON.parse(request.body)
      request.headers["Authorization"] == "Bearer #{KEY}" &&
        body == { "query" => "زكاة الحلي", "limit" => 5, "locale" => "ar", "filters" => { "genres" => [ "hanbali-fiqh" ] } }
    end
  end

  test "unknown genres are dropped and no filters are sent without one" do
    stub_search

    provider.search(query: "nisab of gold", genres: %w[poetry not-a-genre])

    assert_requested(:post, SEARCH_URL) { |request| !JSON.parse(request.body).key?("filters") }
  end

  test "links outside Qaf and Turath, or not https, are not kept" do
    stub_search(body: { "results" => [ PASSAGE.merge("url" => "javascript:alert(1)", "turathUrl" => "https://evil.example/page") ] })

    passage = provider.search(query: "nisab").data.first

    assert_nil passage.url
    assert_nil passage.turath_url
  end

  test "an empty result is an empty list, not an error" do
    stub_search(body: { "results" => [] })

    response = provider.search(query: "something with no match")

    assert response.success?
    assert_empty response.data
  end

  test "without a key it fails as not configured and makes no request" do
    response = provider(key: nil).search(query: "nisab")

    assert_not response.success?
    assert_equal :not_configured, response.error.failure_code
    assert_not_requested :post, SEARCH_URL
  end

  test "authentication and access failures keep their meaning" do
    stub_search(status: 401, body: { "code" => "UNAUTHORIZED", "status" => 401, "message" => "Invalid API key." })
    assert_equal :unauthorized, provider.search(query: "nisab").error.failure_code

    stub_search(status: 403, body: { "code" => "FORBIDDEN", "status" => 403, "message" => "This Qaf account can't use the API." })
    assert_equal :forbidden, provider.search(query: "nisab").error.failure_code
  end

  test "rate limits carry the reason and the wait" do
    stub_search(status: 429, headers: { "Retry-After" => "23" },
                body: { "code" => "RATE_LIMITED", "status" => 429, "message" => "Too many requests. Try again later.",
                        "data" => { "retryAfter" => 23, "reason" => "minute" } })

    error = provider.search(query: "nisab").error

    assert_equal :rate_limited, error.failure_code
    assert_equal "minute", error.rate_limit_reason
    assert_equal 23, error.retry_after
    assert_equal "req-123", error.request_id
  end

  test "the weekly allowance is reported as such" do
    stub_search(status: 429, body: { "code" => "RATE_LIMITED", "status" => 429, "message" => "Too many requests.",
                                     "data" => { "retryAfter" => 86_400, "reason" => "week" } })

    assert_equal "week", provider.search(query: "nisab").error.rate_limit_reason
  end

  test "server errors and timeouts are unavailable, and the key never appears in the error" do
    stub_search(status: 503, body: { "code" => "SERVICE_UNAVAILABLE", "status" => 503, "message" => "Try again." })
    error = provider.search(query: "nisab").error
    assert_equal :unavailable, error.failure_code
    assert_not_includes error.message, KEY

    stub_request(:post, SEARCH_URL).to_timeout
    error = provider.search(query: "nisab").error
    assert_equal :unavailable, error.failure_code
    assert_not_includes error.message, KEY
  end

  test "validation errors are an invalid request" do
    stub_search(status: 422, body: { "code" => "INPUT_VALIDATION_FAILED", "status" => 422, "message" => "Too big",
                                     "data" => { "formErrors" => [], "fieldErrors" => { "query" => [ "Too big" ] } } })

    assert_equal :invalid_request, provider.search(query: "nisab").error.failure_code
  end

  test "an unexpected response shape is unavailable rather than an empty result" do
    stub_search(body: { "answer" => "not a passage list" })

    error = provider.search(query: "nisab").error

    assert_equal :unavailable, error.failure_code
  end
end
