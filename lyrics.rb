# Always start with module SL
require 'cgi'
require 'json'
require 'net/http'
require 'uri'

module SL
  # Give it a unique class name
  class LyricsSearch
    class << self
      # Settings block is required with `trigger` and `searches`
      def settings
        {
          # `trigger` is A regular expression that will trigger this plugin
          # when used with a bang. The one below will trigger on !lyrics or
          # !lyricse.
          trigger: 'lyrics?(e|e?js)?',
          # Every search that the plugin should execute should be individually
          # listed and described in the searches array. This is used for
          # completion and help generation. Do not include the bang (!) in the
          # search keyword.
          searches: [
            ['lyric', 'Song Lyrics Search'],
            ['lyrice', 'Song Lyrics Embed'],
            ['lyricjs', 'Song Lyrics JS Embed']
          ]
        }
      end

      # Every plugin must contain a #search method that takes 3 arguments:
      #
      # - `search_type` will contain the !search trigger that was used (minus the !)
      # - `search_terms` will include everything that came after the !search
      # - `link_text` will contain the text that will be used for the linked
      # text portion of the link. This can usually remain untouched but must
      # be passed back at the end of the function.
      def search(search_type, search_terms, link_text)
        # You can branch to multiple searches by testing the search_type
        case search_type
        when /e$/
          url, _title = SL.ddg("site:genius.com #{search_terms}", link_text)
          embed = url ? get_lyrics(url, search_terms) : nil
          if embed
            # To return an embed, set url (first parameter in the return
            # array) to 'embed', and put the embed contents in the second
            # parameter.
            ['embed', embed, link_text]
          else
            # Use `SL#add_error(title, text)` to add errors to the HTML
            # report. The report will only be shown if errors have been added.
            SL.add_error('No lyrics found', "Song lyrics for #{search_terms} not found")
            false
          end
        when /js$/
          url, _title = SL.ddg("site:genius.com #{search_terms}", link_text)
          if url
            embed = js_embed(url, search_terms)
            if embed
              ['embed', embed, link_text]
            else
              SL.add_error('No lyrics embed', "Could not build a Genius embed for #{search_terms}")
              false
            end
          else
            SL.add_error('No lyrics found', "Song lyrics for #{search_terms} not found")
            false
          end
        else
          # You can perform a DuckDuckGo search using SL#ddg, passing the
          # search terms and link_text. It will return url, title, and
          # link_text. SL#ddg will add its own errors, and if it returns false
          # that will automatically be tested for, no additional error
          # handling is required.
          url, title, link_text = SL.ddg("site:genius.com #{search_terms}", link_text)
          # Always return an array containing the resulting URL, the title,
          # and the link_text variable that was passed in, even if it's
          # unmodified.
          [url, title, link_text]
        end
      end

      # Same programmable search engine SearchLink uses for Google results.
      # Its metatags include genius://songs/<id> when the Genius page itself is blocked.
      GENIUS_SEARCH_CX = '338419ee5ac894523'

      def js_embed(url, search_terms = nil)
        id, title = song_from_google(url, search_terms)
        if id.to_s.empty?
          page_id, page_title = song_from_page(url)
          id = page_id
          title = page_title if title.to_s.strip.empty?
        end

        match_title, lyrics = lrclib_match(search_terms, url)
        title = match_title if title.to_s.strip.empty?
        lyrics = lyrics.to_s.strip
        return false if id.to_s.empty? && lyrics.empty?

        title = 'Lyrics' if title.to_s.strip.empty?
        lyrics_html = lyrics.empty? ? '' : "<p>#{html_break_lines(lyrics)}</p>\n"

        <<~EOEMBED
          <div id='rg_embed_link_#{id}' class='rg_embed_link' data-song-id='#{id}'>
          <p><a href='#{url}'>#{CGI.escapeHTML(title)}</a></p>
          #{lyrics_html}</div>
          #{genius_loader(id) unless id.to_s.empty?}
        EOEMBED
      rescue StandardError
        false
      end

      # embed.js is JavaScript, but Genius serves it as text/html with nosniff,
      # so a script tag never runs and the fallback link is all that remains.
      # Fetch the source and eval it. The lyrics above stay visible if that fails.
      def genius_loader(id)
        <<~EOJS
          <script>
          (function () {
            var el = document.getElementById('rg_embed_link_#{id}');
            if (!el) return;
            var absolutize = function (value) {
              return typeof value === 'string' && value.indexOf('//') === 0 ? 'https:' + value : value;
            };
            var setAttribute = Element.prototype.setAttribute;
            Element.prototype.setAttribute = function (name, value) {
              if (name === 'src' || name === 'href') value = absolutize(value);
              return setAttribute.call(this, name, value);
            };
            var src = Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype, 'src');
            if (src && src.set) {
              Object.defineProperty(HTMLIFrameElement.prototype, 'src', {
                configurable: true,
                enumerable: src.enumerable,
                get: src.get,
                set: function (value) { src.set.call(this, absolutize(value)); }
              });
            }
            var html = [];
            var write = document.write;
            var writeln = document.writeln;
            document.write = function (chunk) { html.push(String(chunk)); };
            document.writeln = function (chunk) { html.push(String(chunk)); };
            fetch('https://genius.com/songs/#{id}/embed.js').then(function (res) {
              if (!res.ok) throw new Error(String(res.status));
              return res.text();
            }).then(function (src) {
              (0, eval)(src);
              document.write = write;
              document.writeln = writeln;
              var markup = html.join('').replace(/(src|href)=(['"])\\/\\//g, '$1=$2https://');
              var box = document.createElement('div');
              box.innerHTML = markup;
              Array.prototype.forEach.call(box.querySelectorAll('link'), function (link) {
                document.head.appendChild(link);
              });
              el.parentNode.insertBefore(box, el);
              Array.prototype.forEach.call(box.querySelectorAll('script'), function (node) {
                var script = document.createElement('script');
                if (node.src) script.src = node.src;
                else script.text = node.text;
                node.parentNode.replaceChild(script, node);
              });
              el.hidden = true;
            }).catch(function () {
              document.write = write;
              document.writeln = writeln;
            });
          })();
          </script>
        EOJS
      end

      def html_break_lines(text)
        CGI.escapeHTML(text.to_s.strip).gsub("\n", "<br>\n")
      end

      def song_from_google(url, search_terms)
        key = SL.config['google_api_key'].to_s
        return [nil, nil] if key.empty? || key =~ /\Ax+\z/i

        item = google_genius_item(url, key)
        if item.nil? && !search_terms.to_s.strip.empty?
          item = google_genius_item("site:genius.com #{search_terms}", key)
        end
        return [nil, nil] unless item

        title = meta_value(item, 'og:title')
        title = item['title'].to_s.sub(/\s+Lyrics\b.*\z/i, '').strip if title.empty?
        [song_id_from_item(item), title]
      rescue StandardError
        [nil, nil]
      end

      def google_genius_item(query, key)
        q = URI.encode_www_form_component(query.to_s)
        token = URI.encode_www_form_component(key)
        body = http_get("https://customsearch.googleapis.com/customsearch/v1?cx=#{GENIUS_SEARCH_CX}&q=#{q}&num=3&key=#{token}")
        return nil if body.nil? || body.empty?

        items = JSON.parse(body)['items']
        return nil unless items.is_a?(Array)

        target = genius_slug(query)
        if target.empty?
          items.find { |item| item['link'].to_s.include?('genius.com') && song_id_from_item(item) }
        else
          items.find { |item| genius_slug(item['link']) == target && song_id_from_item(item) }
        end
      end

      def song_id_from_item(item)
        id = meta_value(item, 'twitter:app:url:iphone')[%r{genius://songs/(\d+)}, 1]
        id || JSON.generate(item)[%r{/songs/(\d+)}, 1]
      end

      def meta_value(item, name)
        tags = (((item['pagemap'] || {})['metatags']) || []).first || {}
        CGI.unescapeHTML(tags[name].to_s)
      end

      def song_from_page(url)
        return [nil, nil] unless SL::URL.valid_link?(url)

        body = Curl::Html.new(url).body.to_s
        return [nil, nil] if body.empty? || cloudflare_page?(body)

        api_path = body[/\\"apiPath\\":\\"(\/songs\/\d+)\\"/, 1]
        api_path ||= body[/"apiPath":"(\/songs\/\d+)"/, 1]
        id = api_path ? api_path[/\d+\z/] : nil
        id ||= body[/data-song-id=['"](\d+)['"]/, 1]
        [id, genius_title(body)]
      rescue StandardError
        [nil, nil]
      end

      # Any additional helper methods can be defined after #search
      def get_lyrics(url, search_terms)
        lyrics = fetch_genius_lyrics(url) if SL::URL.valid_link?(url)
        lyrics ||= fetch_lrclib_lyrics(search_terms, url)
        lyrics || false
      end

      def fetch_genius_lyrics(url)
        page = Curl::Html.new(url)
        body = page.body.to_s
        return nil if body.empty? || cloudflare_page?(body)

        chunks = genius_lyric_chunks(body)
        return nil if chunks.empty?

        text = clean_html_lyrics(chunks.join("\n"))
        return nil if text.length < 40

        format_lyrics(genius_title(body, page), text, url)
      rescue StandardError
        nil
      end

      def fetch_lrclib_lyrics(search_terms, url)
        title, lyrics = lrclib_match(search_terms, url)
        return nil if lyrics.to_s.strip.empty?

        format_lyrics(title, lyrics, url)
      end

      def lrclib_match(search_terms, url)
        query = search_terms.to_s.strip
        return nil if query.empty?

        body = http_get("https://lrclib.net/api/search?q=#{URI.encode_www_form_component(query)}")
        return nil if body.nil? || body.empty?

        results = JSON.parse(body)
        return nil unless results.is_a?(Array)

        slug = genius_slug(url)
        query_norm = normalize_name(query)
        best = nil
        best_score = 0

        results.each do |row|
          next unless row.is_a?(Hash)

          lyrics = row['plainLyrics'].to_s.strip
          next if lyrics.empty?

          track = row['trackName'].to_s
          artist = row['artistName'].to_s
          track_norm = normalize_name(track)
          next if track_norm.empty?
          next unless query_norm.include?(track_norm) || (!slug.empty? && slug.include?(track_norm))

          score = score_lyrics_match(query_norm, slug, track_norm, artist)
          score += [lyrics.length / 400, 4].min
          next unless score > best_score

          best_score = score
          best = row.merge('_lyrics' => lyrics)
        end

        return nil if best.nil?

        title = [best['artistName'], best['trackName']].map { |part| part.to_s.strip }.reject(&:empty?).join(' - ')
        [title, best['_lyrics']]
      rescue StandardError
        nil
      end

      def genius_lyric_chunks(body)
        chunks = body.scan(/data-lyrics-container=(['"])true\1[^>]*>(.*?)(?=data-lyrics-container=|class=(['"])LyricsFooter|RightSidebar|<footer)/m)
                     .map { |match| match[1] }
        return chunks unless chunks.empty?

        body.scan(%r{class=(['"])Lyrics(?:__Container)?-[^'"]*\1[^>]*>(.*?)</div><div class=(['"])LyricsFooter}m)
            .map { |match| match[1] }
      end

      def genius_title(body, page = nil)
        match = body.match(/_sf_async_config\.title = '(.*?) \| Genius Lyrics'/)
        return match[1].gsub(/\\/, '').sub(/ Lyrics\z/, '').scrub if match

        title = body[/property=(['"])og:title\1[^>]*content=(['"])(.*?)\2/i, 3].to_s
        title = body[/content=(['"])(.*?)\1[^>]*property=(['"])og:title\3/i, 2].to_s if title.empty?
        title = CGI.unescapeHTML(title)
        title = page.title.to_s if title.empty? && page
        title = title.sub(/\s*(?:\||—|-)\s*Genius Lyrics\s*\z/i, '').sub(/ Lyrics\z/i, '').strip
        title = '' if title.casecmp('genius').zero?
        title
      end

      def genius_slug(url)
        slug = url.to_s[%r{genius\.com/([^/?#]+)}i, 1].to_s
        normalize_name(slug.sub(/-lyrics\z/i, '').tr('-', ' '))
      end

      def score_lyrics_match(query_norm, slug, track_norm, artist)
        score = 0
        score += 8 if query_norm.include?(track_norm)
        score += 6 if !slug.empty? && slug.include?(track_norm)

        artist_words = normalize_name(artist).split.reject { |word| word.length < 3 }
        if artist_words.length > 1
          score += 5 if artist_words.all? { |word| query_norm.include?(word) }
          score += 5 if !slug.empty? && artist_words.all? { |word| slug.include?(word) }
        end
        score
      end

      def normalize_name(str)
        str.to_s.downcase.gsub(/['’`]/, '').gsub(/[^a-z0-9]+/, ' ').strip
      end

      def clean_html_lyrics(html)
        CGI.unescapeHTML(html.to_s)
           .gsub(%r{<br\s*/?>}i, "\n")
           .gsub(%r{</p>}i, "\n")
           .gsub(%r{<[^>]+>}, '')
           .gsub(/You might also like/, '')
           .gsub(/[ \t]+\n/, "\n")
           .gsub(/\n{3,}/, "\n\n")
           .strip
      end

      def format_lyrics(title, lyrics, url)
        text = lyrics.to_s.gsub(/\r\n/, "\n").strip
        return nil if text.empty?

        parts = []
        heading = title.to_s.strip
        parts << heading unless heading.empty?
        parts << text.code_indent
        parts << url if url && !url.empty?
        "#{parts.join("\n\n")}\n"
      end

      def cloudflare_page?(body)
        body.include?('cloudflare_error.challenge') ||
          body.include?('cf-browser-verification') ||
          body.include?('Just a moment')
      end

      def http_get(url)
        uri = URI(url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == 'https'
        http.open_timeout = 10
        http.read_timeout = 20
        request = Net::HTTP::Get.new(uri.request_uri)
        request['User-Agent'] = 'SearchLink lyrics plugin (https://brettterpstra.com/projects/searchlink/)'
        request['Accept'] = 'application/json'
        response = http.request(request)
        return nil unless response.is_a?(Net::HTTPSuccess)

        response.body
      rescue StandardError
        nil
      end
    end

    # At the end of the search class, you must register it as a plugin. This
    # method takes a title, a type (:search for a search plugin), and the
    # unique class. When running #register within the search class itself,
    # you can just use `self`.
    SL::Searches.register 'lyrics', :search, self
  end

  # SearchLink builds the notification with a single-quoted shell string.
  # A straight apostrophe in the subtitle (common in song titles) closes
  # that quote and the shell reports "unexpected EOF while looking for
  # matching `"`. Pass the AppleScript as an argument so the shell never
  # parses the title.
  class << self
    def notify(title, subtitle)
      return unless SL.config['notifications']

      quote = lambda do |text|
        text.to_s.gsub('\\', '\\\\').gsub('"', '\\"')
      end
      script = %(display notification "SearchLink" with title "#{quote.call(title)}" subtitle "#{quote.call(subtitle)}")
      system('osascript', '-e', script)
    end
  end
end
