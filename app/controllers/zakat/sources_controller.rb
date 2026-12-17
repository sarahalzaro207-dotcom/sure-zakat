# Searches Qaf's library of classical Islamic books for passages and shows
# them as retrieved references. Nothing here generates, summarises or rewrites
# a ruling, and nothing reads or changes the user's accounts or assessments.
class Zakat::SourcesController < ApplicationController
  before_action :require_preview_features!

  # Qaf allows 60 requests a minute and 2,500 searches a week per account,
  # shared by everyone on this server, so one user cannot spend it all.
  rate_limit to: 10, within: 1.minute, by: -> { Current.user.id }, only: :create, name: "qaf-search",
             with: -> { render_results(error: :local_rate_limited, status: :too_many_requests) }

  # Choice on the form => Qaf genre slugs sent with the search.
  GENRE_CHOICES = {
    "hanbali-fiqh" => %w[hanbali-fiqh],
    "all-fiqh" => Provider::Qaf::FIQH_GENRES,
    "hanafi-fiqh" => %w[hanafi-fiqh],
    "maliki-fiqh" => %w[maliki-fiqh],
    "shafii-fiqh" => %w[shafii-fiqh],
    "general-fiqh" => %w[general-fiqh fiqh-issues],
    "fatwas" => %w[fatwas],
    "all-books" => []
  }.freeze
  DEFAULT_GENRE = "hanbali-fiqh".freeze

  RESULT_LIMIT = 10
  CACHE_TTL = 12.hours

  def create
    @query = params[:qaf_query].to_s.strip.first(Provider::Qaf::MAX_QUERY_LENGTH)
    @genre = GENRE_CHOICES.key?(params[:genre]) ? params[:genre] : DEFAULT_GENRE
    return render_results(error: :blank_query) if @query.blank?

    response = search
    if response.success?
      render_results(passages: response.data)
    else
      render_results(error: response.error)
    end
  end

  private
    # Successful searches are cached (Qaf's own advice, and it saves the
    # weekly allowance); failures are not, so a fixed key works at once.
    def search
      locale = @query.match?(/\p{Arabic}/) ? "ar" : "en"
      key = [ "qaf-search", Digest::SHA256.hexdigest([ @query, @genre, locale ].join("\u0000")) ]

      cached = Rails.cache.read(key)
      return Provider::Response.new(success?: true, data: cached, error: nil) if cached

      response = Provider::Qaf.new.search(query: @query, genres: GENRE_CHOICES.fetch(@genre), locale: locale, limit: RESULT_LIMIT)
      Rails.cache.write(key, response.data, expires_in: CACHE_TTL) if response.success?
      response
    end

    def render_results(passages: nil, error: nil, status: :ok)
      render :create, locals: { passages: passages, error: error, query: @query }, status: status
    end
end
