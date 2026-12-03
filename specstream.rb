# frozen_string_literal: true

# SpecStream Web Search plugin
# Searches the live web with SpecStream (https://specstream.ai) and returns the
# first usable result as a link.
#
# Requires a SpecStream API key. Add it to ~/.searchlink as:
#
#     specstream_api_key: YOUR_KEY
#
# or export SPECSTREAM_API_KEY in the environment SearchLink runs in.
#
# Adds search `!ss`
#
module SL
  # Find a source URL through the SpecStream Web Search API.
  class SpecStreamSearch
    ENDPOINT = URI("https://api.specstream.ai/v1/web-search")
    USER_AGENT = "SearchLink/#{SL::VERSION}"
    NETWORK_ERRORS = [
      IOError, SystemCallError, SocketError, OpenSSL::SSL::SSLError,
      Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::OpenTimeout, Net::ReadTimeout, Zlib::Error
    ].freeze

    class RequestError < StandardError; end

    class << self
      def settings
        {
          trigger: "ss",
          searches: [["ss", "SpecStream Web Search"]],
          config: [
            {
              key: "specstream_api_key",
              value: "xxxxxx",
              required: false,
              description: "SpecStream API key for !ss web search (see https://specstream.ai)"
            }
          ]
        }
      end

      def search(_search_type, search_terms, link_text)
        key = api_key
        unless key
          SL.add_error("SpecStream error", "Missing SpecStream API key (specstream_api_key or SPECSTREAM_API_KEY)")
          return [false, "SpecStream API key not configured", link_text]
        end

        query = search_terms.gsub("%22", '"')
        search_results(query, key).each do |result|
          next unless result.is_a?(Hash) && source_url?(result["url"])

          url = result.fetch("url")
          title = safe_title(result["title"], url)
          return [url, title, link_text]
        end

        [false, "No SpecStream search results", link_text]
      rescue RequestError, JSON::ParserError, *NETWORK_ERRORS
        SL.add_error("SpecStream error", "Could not get results from SpecStream Web Search")
        [false, "SpecStream search failed", link_text]
      end

      private

      def api_key
        [SL.config["specstream_api_key"], ENV.fetch("SPECSTREAM_API_KEY", nil)].each do |candidate|
          key = candidate.to_s.strip
          return key unless key.empty? || key.match?(/\A(x{4,})?\z/i)
        end
        nil
      end

      def search_results(query, key)
        uri = ENDPOINT.dup
        uri.query = URI.encode_www_form(q: query, num: 5, speed: "fast")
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

        # Results arrive as {"data": {"sources": [{"url", "title", "snippet", ...}]}}.
        payload = JSON.parse(body)
        data = payload["data"] if payload.is_a?(Hash)
        sources = data["sources"] if data.is_a?(Hash)
        raise RequestError unless sources.is_a?(Array)

        sources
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

    SL::Searches.register "specstream", :search, self
  end
end
