import 'package:kumaflow_podcast/kumaflow_podcast.dart';
import 'package:test/test.dart';

const _rss = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"
     xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
     xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>Test Podcast</title>
    <link>https://example.com</link>
    <description>Описание &lt;b&gt;подкаста&lt;/b&gt;</description>
    <itunes:author>Test Author</itunes:author>
    <itunes:image href="https://example.com/cover.jpg"/>
    <item>
      <title>Episode One</title>
      <description>Hello &lt;i&gt;world&lt;/i&gt;</description>
      <pubDate>Wed, 02 Oct 2002 13:00:00 GMT</pubDate>
      <itunes:duration>02:05</itunes:duration>
      <guid>ep-1</guid>
      <enclosure url="https://cdn.example.com/ep1.mp3" type="audio/mpeg" length="1"/>
    </item>
    <item>
      <title>No audio</title>
      <description>skip me</description>
    </item>
  </channel>
</rss>
''';

void main() {
  final parser = PodcastRssParser();

  test('parses podcast metadata', () {
    final p = parser.parsePodcast(_rss, 'https://example.com/feed.xml');
    expect(p.title, 'Test Podcast');
    expect(p.author, 'Test Author');
    expect(p.imageUrl, 'https://example.com/cover.jpg');
    expect(p.description, 'Описание подкаста');
    expect(p.feedUrl, 'https://example.com/feed.xml');
    expect(p.id, startsWith('podcast-'));
  });

  test('parses episodes and skips items without audio', () {
    final p = parser.parsePodcast(_rss, 'https://example.com/feed.xml');
    final eps = parser.parseEpisodes(_rss, p.id);
    expect(eps, hasLength(1));
    expect(eps.first.title, 'Episode One');
    expect(eps.first.audioUrl, 'https://cdn.example.com/ep1.mp3');
    expect(eps.first.duration, 125);
    expect(eps.first.guid, 'ep-1');
    expect(eps.first.publishedAt, DateTime.utc(2002, 10, 2, 13));
    expect(eps.first.description, 'Hello world');
  });

  test('episode ids stay stable across re-parses (offline downloads)', () {
    final p1 = parser.parsePodcast(_rss, 'https://example.com/feed.xml');
    final p2 = parser.parsePodcast(_rss, 'https://example.com/feed.xml');
    final e1 = parser.parseEpisodes(_rss, p1.id);
    final e2 = parser.parseEpisodes(_rss, p2.id);
    expect(p1.id, p2.id);
    expect(e1.first.id, e2.first.id);
    expect(e1.first.id, startsWith('ep-'));
  });

  test('duration parser supports seconds and hh:mm:ss', () {
    expect(parser.parseDuration('90'), 90);
    expect(parser.parseDuration('1:30'), 90);
    expect(parser.parseDuration('1:02:03'), 3723);
  });

  test('finds generic RSS link in HTML', () {
    const html = '<html><head>'
        '<link rel="alternate" type="application/rss+xml" href="/rss.xml">'
        '</head><body></body></html>';
    final url = PodcastRssDiscovery()
        .extractRssUrlFromHtml(html, 'https://example.com/show');
    expect(url, 'https://example.com/rss.xml');
  });

  test('reads podster data-page rss_url', () {
    const html = '<div data-page="{&quot;props&quot;:{&quot;podcast&quot;:'
        '{&quot;rss_url&quot;:&quot;https://cdn.example.com/rss&quot;}}}"></div>';
    final url = PodcastRssDiscovery()
        .extractRssUrlFromHtml(html, 'https://podster.fm/podcast/1');
    expect(url, 'https://cdn.example.com/rss');
  });
}
