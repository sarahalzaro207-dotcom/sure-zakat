# Qaf (https://docs.qaf.ai), a search API over a library of classical Arabic
# Islamic books. It retrieves passages; it does not generate answers. This
# client only calls POST /v1/search and returns the passages as Qaf sent them,
# so callers can quote and cite them but never present them as a ruling.
#
# The key comes from QAF_API_KEY and is only ever sent in the Authorization
# header to api.qaf.ai; it is not logged and never reaches the browser.
class Provider::Qaf < Provider
  extend SslConfigurable

  Error = Class.new(Provider::Error)

  BASE_URL = "https://api.qaf.ai/v1".freeze

  # Book genres a fiqh search may be limited to (Qaf's own slugs). A genre
  # describes a book, not a topic, so the topic stays in the query.
  FIQH_GENRES = %w[
    hanbali-fiqh hanafi-fiqh maliki-fiqh shafii-fiqh general-fiqh fiqh-issues fatwas
  ].freeze

  MAX_QUERY_LENGTH = 2000
  MAX_LIMIT = 20

  # Links are rendered on the page, so only Qaf's and Turath's own https pages
  # are kept from a response.
  LINK_HOSTS = %w[qaf.ai www.qaf.ai app.turath.io].freeze

  Passage = Data.define(:id, :title, :text, :pages, :book_title, :book_title_arabic,
                        :author_name, :author_name_arabic, :url, :turath_url)

  # failure_code: :not_configured, :unauthorized, :forbidden, :rate_limited,
  # :invalid_request or :unavailable. retry_after is in seconds when Qaf gives
  # it; rate_limit_reason is "minute", "week" or "invalid_keys".
  SearchError = Class.new(Error) do
    attr_reader :retry_after, :rate_limit_reason, :request_id

    def initialize(message, failure_code:, retry_after: nil, rate_limit_reason: nil, request_id: nil)
      super(message, failure_code: failure_code)
      @retry_after = retry_after
      @rate_limit_reason = rate_limit_reason
      @request_id = request_id
    end
  end

  def self.configured?
    ENV["QAF_API_KEY"].present?
  end

  # A search runs in the request thread, so it fails fast instead of retrying:
  # Qaf answers 503 itself after 30 seconds, and retries would spend the
  # account's 60-a-minute budget.
  def initialize(api_key: ENV["QAF_API_KEY"], timeout: 20)
    @api_key = api_key
    @timeout = timeout
  end

  # Returns a Provider::Response whose data is an Array of Passage, best match
  # first. locale ("ar" or "en") sets the language of book and author names;
  # passage text is always the Arabic of the printed edition.
  def search(query:, genres: [], locale: "en", limit: 10)
    with_provider_response(error_transformer: ->(error) { to_search_error(error) }) do
      raise SearchError.new("QAF_API_KEY is not set", failure_code: :not_configured) if @api_key.blank?

      body = {
        query: query.to_s.strip.first(MAX_QUERY_LENGTH),
        limit: limit.to_i.clamp(1, MAX_LIMIT),
        locale: locale.to_s == "ar" ? "ar" : "en"
      }
      genres = Array(genres) & FIQH_GENRES
      body[:filters] = { genres: genres } if genres.any?

      response = client.post("search", body)
      results = response.body.is_a?(Hash) ? response.body["results"] : nil
      raise SearchError.new("Unexpected Qaf response shape", failure_code: :unavailable, request_id: request_id(response)) unless results.is_a?(Array)

      results.filter_map { |result| to_passage(result) }
    end
  end

  private
    def client
      @client ||= Faraday.new(url: "#{BASE_URL}/", ssl: self.class.faraday_ssl_options) do |faraday|
        faraday.options.open_timeout = [ 5, @timeout ].min
        faraday.options.timeout = @timeout
        faraday.request :json
        faraday.response :raise_error
        faraday.response :json, content_type: /\bjson$/
        faraday.headers["Accept"] = "application/json"
        faraday.headers["Authorization"] = "Bearer #{@api_key}"
      end
    end

    def to_passage(result)
      return unless result.is_a?(Hash) && result["text"].present?

      Passage.new(
        id: result["id"].to_s,
        title: result["title"].to_s,
        text: result["text"].to_s,
        pages: Array(result["pages"]).filter_map { |page| page.slice("vol", "page") if page.is_a?(Hash) },
        book_title: result.dig("book", "title").to_s,
        book_title_arabic: result.dig("book", "titleArabic").to_s,
        author_name: result.dig("author", "name").to_s,
        author_name_arabic: result.dig("author", "nameArabic").to_s,
        url: safe_link(result["url"]),
        turath_url: safe_link(result["turathUrl"])
      )
    end

    def safe_link(value)
      uri = URI.parse(value.to_s)
      uri.to_s if uri.is_a?(URI::HTTPS) && uri.host.to_s.downcase.in?(LINK_HOSTS)
    rescue URI::InvalidURIError
      nil
    end

    # Maps Qaf's documented statuses to a failure_code the page can explain.
    # Only the status, Qaf's error code and its request id are kept: the
    # request (and so the key) is never part of the error.
    def to_search_error(error)
      return error if error.is_a?(SearchError)

      unless error.is_a?(Faraday::Error) && error.response
        return SearchError.new("Qaf is unavailable (#{error.class})", failure_code: :unavailable)
      end

      status = error.response[:status].to_i
      body = error.response[:body]
      body = (JSON.parse(body) rescue {}) if body.is_a?(String)
      body = {} unless body.is_a?(Hash)
      headers = error.response[:headers] || {}
      details = { failure_code: failure_code_for(status), request_id: headers["x-request-id"] }

      if status == 429
        details[:retry_after] = (headers["retry-after"] || body.dig("data", "retryAfter")).to_i.nonzero?
        details[:rate_limit_reason] = body.dig("data", "reason")
      end

      SearchError.new("Qaf returned #{status} #{body["code"]}".strip, **details)
    end

    def failure_code_for(status)
      case status
      when 401 then :unauthorized
      when 403 then :forbidden
      when 429 then :rate_limited
      when 400, 413, 422 then :invalid_request
      else :unavailable
      end
    end

    def request_id(response)
      response.headers["x-request-id"]
    end
end
