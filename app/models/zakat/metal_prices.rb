# Today's gold and silver prices in US dollars per gram, from the free
# gold-api.com endpoint (no key). The price is for the day it is asked on:
# the source keeps no history, so a past assessment date has no price and the
# caller must say so instead of guessing. Cached for a few hours so a page
# view does not hit the network every time.
module Zakat
  class MetalPrices
    URL = "https://api.gold-api.com/price/%s".freeze
    GRAMS_PER_TROY_OUNCE = BigDecimal("31.1034768")
    SYMBOLS = { "gold" => "XAU", "silver" => "XAG" }.freeze
    CACHE_TTL = 6.hours

    # { "gold" => BigDecimal, "silver" => BigDecimal } in USD per gram, or nil
    # when either price cannot be had.
    def usd_per_gram
      Rails.cache.fetch("zakat/metal_prices/#{Date.current.iso8601}", expires_in: CACHE_TTL, skip_nil: true) do
        prices = SYMBOLS.transform_values { |symbol| fetch_ounce_price(symbol) }
        prices.values.all? ? prices.transform_values { |ounce| ounce / GRAMS_PER_TROY_OUNCE } : nil
      end
    end

    private
      def fetch_ounce_price(symbol)
        response = Faraday.new(request: { timeout: 5, open_timeout: 3 }).get(format(URL, symbol))
        return unless response.success?

        price = JSON.parse(response.body)["price"]
        price.present? && price.to_d.positive? ? price.to_d : nil
      rescue Faraday::Error, JSON::ParserError
        nil
      end
  end
end
