# frozen_string_literal: true

# SearchApi Google Search plugin
# Searches Google through SearchApi (https://www.searchapi.io) and returns the
# first usable organic result as a link.
#
# Google wraps many organic links in a session-bound google.com/goto redirect.
# The plugin follows each one a single hop to get the destination URL and skips
# it when Google answers with its interstitial page instead, so a google.com/goto
# link never ends up in your document.
#
# Requires a SearchApi API key. Add it to your SearchLink config
# (~/.config/searchlink/config.yaml, or ~/.searchlink on older setups) as:
#
#     searchapi_api_key: YOUR_KEY
#
# or export SEARCHAPI_API_KEY in the environment SearchLink runs in.
#
# Adds search `!sapi`
#
module SL
  # Find a source URL through the SearchApi Google Search API.
  class SearchApiSearch
    ENDPOINT = URI("https://www.searchapi.io/api/v1/search")
    USER_AGENT = "SearchLink/#{SL::VERSION}"
    NO_RESULTS = "Google didn't return any results."
    GOOGLE_REDIRECT = %r{\Ahttps?://(?:www\.)?google\.com/(?:goto|url|sorry)\b}.freeze
    NETWORK_ERRORS = [
      IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError,
      Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::OpenTimeout, Net::ReadTimeout, Zlib::Error
    ].freeze

    class RequestError < StandardError; end

    class << self
      def settings
        {
          trigger: "sapi",
          searches: [["sapi", "SearchApi Google Search"]],
          config: [
            {
              key: "searchapi_api_key",
              value: "xxxxxx",
              required: false,
              description: "SearchApi API key for !sapi Google search (see https://www.searchapi.io)"
            }
          ]
        }
      end

      def search(_search_type, search_terms, link_text)
        key = api_key
        unless key
          SL.add_error("SearchApi error", "Missing SearchApi API key (searchapi_api_key or SEARCHAPI_API_KEY)")
          return [false, "SearchApi API key not configured", link_text]
        end

        query = search_terms.gsub("%22", '"')
        search_results(query, key).each do |result|
          next unless result.is_a?(Hash)

          url = destination(result["link"])
          next unless url

          title = safe_title(result["title"], url)
          return [url, title, link_text]
        end

        [false, "No SearchApi search results", link_text]
      rescue RequestError, JSON::ParserError, *NETWORK_ERRORS
        SL.add_error("SearchApi error", "Could not get results from SearchApi")
        [false, "SearchApi search failed", link_text]
      end

      private

      def api_key
        [SL.config["searchapi_api_key"], ENV.fetch("SEARCHAPI_API_KEY", nil)].each do |candidate|
          key = candidate.to_s.strip
          return key unless key.empty? || key.match?(/\A(x{4,})?\z/i)
        end
        nil
      end

      def search_results(query, key)
        uri = ENDPOINT.dup
        uri.query = URI.encode_www_form(engine: "google", q: query, num: 5)
        timeout = SL.config["timeout"]
        options = { use_ssl: uri.scheme == "https", open_timeout: timeout, read_timeout: timeout }
        headers = {
          "Accept" => "application/json",
          "Authorization" => "Bearer #{key}",
          "User-Agent" => USER_AGENT
        }
        response = Net::HTTP.start(uri.host, uri.port, **options) { |http| http.get(uri.request_uri, headers) }
        raise RequestError unless response.is_a?(Net::HTTPSuccess)

        body = response.body.to_s.dup.force_encoding(Encoding::UTF_8)
        raise RequestError unless body.valid_encoding?

        # Results arrive as {"organic_results": [{"title", "link", "snippet", ...}]}.
        # A search with no results is a 200 with only {"error": "Google didn't return any results."}.
        payload = JSON.parse(body)
        raise RequestError unless payload.is_a?(Hash)

        results = payload["organic_results"]
        return results if results.is_a?(Array)
        return [] if payload["error"] == NO_RESULTS

        raise RequestError
      end

      def destination(link)
        link = resolve_redirect(link) if google_redirect?(link)
        link if source_url?(link) && !google_redirect?(link)
      end

      def google_redirect?(link)
        link.is_a?(String) && link.match?(GOOGLE_REDIRECT)
      end

      # One request without following redirects: Google usually answers a goto link with the
      # destination in Location, and sometimes with an interstitial page, which is skipped.
      def resolve_redirect(link)
        uri = URI.parse(link)
        timeout = SL.config["timeout"]
        options = { use_ssl: uri.scheme == "https", open_timeout: timeout, read_timeout: timeout }
        response = Net::HTTP.start(uri.host, uri.port, **options) do |http|
          http.request_get(uri.request_uri, { "User-Agent" => USER_AGENT })
        end
        response["location"] if response.is_a?(Net::HTTPRedirection)
      rescue URI::InvalidURIError, *NETWORK_ERRORS
        nil
      end

      def source_url?(url)
        return false unless url.is_a?(String) && url.ascii_only?

        # Ruby's URI parser accepts query characters that can change a Markdown destination.
        return false if url.match?(/[[:cntrl:] <>`"\\]|&(?:[a-z][a-z0-9]*|\#(?:\d+|x[0-9a-f]+));/i)

        uri = URI.parse(url)
        return false unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty? && !uri.userinfo

        # Optional confirmation, validation notifications, and shortening pass URLs to shell-backed tools.
        shell_destination = SL.config["confirm"] || SL.shortener != :none ||
                            (SL.config["validate_links"] && SL.config["notifications"])
        return false if shell_destination && url.match?(/['$]/)

        # SearchLink inserts the URL verbatim in a Markdown link destination.
        depth = 0
        url.scan(/[()]/).each do |paren|
          depth += paren == "(" ? 1 : -1
          return false if depth.negative?
        end
        depth.zero?
      rescue URI::InvalidURIError
        false
      end

      def safe_title(title, url)
        text = title.is_a?(String) ? title : ""
        text = text.remove_seo(url) if SL.config["remove_seo"]
        text = text.gsub(/[[:cntrl:]\p{Zl}\p{Zp}]/, " ").strip
        text = url if text.empty?

        # A page title can become the label of an otherwise empty Markdown link.
        text.gsub(/[&<>"'\[\]\\`*_~|]/) { |character| "&##{character.ord};" }
      end
    end

    SL::Searches.register "searchapi", :search, self
  end
end
