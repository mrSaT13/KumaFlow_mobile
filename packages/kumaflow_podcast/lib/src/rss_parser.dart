import 'package:xml/xml.dart' as xml;

import 'ids.dart';
import 'models.dart';

/// RSS/Atom parser for podcast feeds. No Flutter, no IO.
class PodcastRssParser {
  Podcast parsePodcast(String xmlString, String feedUrl) {
    final doc = xml.XmlDocument.parse(xmlString);
    final channel = doc.findAllElements('channel').firstOrNull ??
        doc.findAllElements('feed').firstOrNull;
    if (channel == null) throw Exception('Invalid RSS: no channel');

    String getText(String tag) {
      final el = channel.findElements(tag).firstOrNull;
      if (el != null) return el.innerText.trim();
      for (final e in channel.children.whereType<xml.XmlElement>()) {
        if (e.name.local == tag) return e.innerText.trim();
      }
      return '';
    }

    String getNsText(String ns, String tag) {
      for (final e in channel.children.whereType<xml.XmlElement>()) {
        if (e.name.local == tag && e.name.prefix == ns) {
          return e.innerText.trim();
        }
      }
      try {
        final el = channel.findElements('$ns:$tag').firstOrNull;
        if (el != null) return el.innerText.trim();
      } catch (_) {}
      return '';
    }

    final title = getText('title').isNotEmpty
        ? getText('title')
        : 'Unknown Podcast';
    String author = getText('author');
    if (author.isEmpty) author = getNsText('itunes', 'author');
    if (author.isEmpty) {
      for (final e in channel.children.whereType<xml.XmlElement>()) {
        if (e.name.local == 'creator') {
          author = e.innerText.trim();
          break;
        }
      }
    }
    if (author.isEmpty) author = 'Unknown Author';

    String description = getText('description');
    if (description.isEmpty) description = getNsText('itunes', 'summary');

    String imageUrl = '';
    for (final e in channel.children.whereType<xml.XmlElement>()) {
      if (e.name.local == 'image' && e.name.prefix == 'itunes') {
        imageUrl = e.getAttribute('href') ?? '';
        break;
      }
      if (e.name.local == 'image' && e.name.prefix == 'podcast') {
        if (imageUrl.isEmpty) imageUrl = e.getAttribute('href') ?? '';
      }
    }
    if (imageUrl.isEmpty) {
      final imgEl = channel.findElements('image').firstOrNull;
      if (imgEl != null) {
        final urlEl = imgEl.findElements('url').firstOrNull;
        if (urlEl != null) imageUrl = urlEl.innerText.trim();
      }
    }

    final link = getText('link');

    return Podcast(
      id: generatePodcastId(feedUrl),
      title: stripHtml(title),
      description: stripHtml(description),
      author: stripHtml(author),
      link: link.isEmpty ? null : link,
      imageUrl: imageUrl.isEmpty ? null : imageUrl,
      feedUrl: feedUrl,
      episodeCount: 0,
    );
  }

  List<PodcastEpisode> parseEpisodes(String xmlString, String podcastId) {
    final doc = xml.XmlDocument.parse(xmlString);
    final channel = doc.findAllElements('channel').firstOrNull ??
        doc.findAllElements('feed').firstOrNull;
    if (channel == null) return [];
    final items = channel.findElements('item').toList();
    final entries = channel.findElements('entry').toList();
    final nodes = items.isNotEmpty ? items : entries;
    final episodes = <PodcastEpisode>[];

    for (var i = 0; i < nodes.length; i++) {
      final item = nodes[i];

      String getT(String tag) {
        final el = item.findElements(tag).firstOrNull;
        if (el != null) return el.innerText.trim();
        for (final e in item.children.whereType<xml.XmlElement>()) {
          if (e.name.local == tag) return e.innerText.trim();
        }
        return '';
      }

      String getNs(String ns, String tag) {
        for (final e in item.children.whereType<xml.XmlElement>()) {
          if (e.name.local == tag && e.name.prefix == ns) {
            return e.innerText.trim();
          }
        }
        try {
          final el = item.findElements('$ns:$tag').firstOrNull;
          if (el != null) return el.innerText.trim();
        } catch (_) {}
        return '';
      }

      final title = getT('title').isNotEmpty ? getT('title') : 'Episode ${i + 1}';
      String desc = getT('description');
      if (desc.isEmpty) desc = getNs('itunes', 'summary');
      if (desc.isEmpty) desc = getT('summary');

      final pubDateStr = getT('pubDate').isNotEmpty
          ? getT('pubDate')
          : (getT('published').isNotEmpty ? getT('published') : getT('updated'));
      final pubDate =
          pubDateStr.isEmpty ? null : parseRfc822(pubDateStr);

      final durationStr = getNs('itunes', 'duration');
      final duration = durationStr.isEmpty ? 0 : parseDuration(durationStr);

      String audioUrl = '';
      for (final e in item.children.whereType<xml.XmlElement>()) {
        if (e.name.local == 'enclosure') {
          audioUrl = e.getAttribute('url') ?? '';
          break;
        }
      }
      if (audioUrl.isEmpty) {
        final enc = item.findElements('enclosure').firstOrNull;
        if (enc != null) audioUrl = enc.getAttribute('url') ?? '';
      }
      if (audioUrl.isEmpty) {
        for (final e in item.children.whereType<xml.XmlElement>()) {
          if (e.name.local == 'content' && e.getAttribute('url') != null) {
            audioUrl = e.getAttribute('url')!;
            break;
          }
        }
      }
      // Atom: <link rel="enclosure" href="...">
      if (audioUrl.isEmpty) {
        for (final e in item.findElements('link')) {
          if (e.getAttribute('rel') == 'enclosure') {
            audioUrl = e.getAttribute('href') ?? '';
            if (audioUrl.isNotEmpty) break;
          }
        }
      }
      if (audioUrl.isEmpty) continue; // skip items without audio

      String? img;
      for (final e in item.children.whereType<xml.XmlElement>()) {
        if (e.name.local == 'image' && e.name.prefix == 'itunes') {
          img = e.getAttribute('href');
          break;
        }
      }

      final guid = getT('guid').isNotEmpty ? getT('guid') : getT('id');

      episodes.add(PodcastEpisode(
        id: generateEpisodeId(podcastId, i, guid: guid, audioUrl: audioUrl),
        podcastId: podcastId,
        title: stripHtml(title),
        description: stripHtml(desc),
        audioUrl: audioUrl,
        imageUrl: img,
        duration: duration,
        publishedAt: pubDate,
        guid: guid.isEmpty ? null : guid,
      ));
    }
    return episodes;
  }

  int parseDuration(String s) {
    s = s.trim();
    if (s.isEmpty) return 0;
    if (s.contains(':')) {
      final parts = s.split(':').map((e) => int.tryParse(e) ?? 0).toList();
      if (parts.length == 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
      if (parts.length == 2) return parts[0] * 60 + parts[1];
      if (parts.length == 1) return parts[0];
    }
    return int.tryParse(s) ?? 0;
  }

  String stripHtml(String s) {
    if (!s.contains('<')) return s;
    return s.replaceAll(RegExp(r'<[^>]*>'), '').trim();
  }

  bool looksLikeHtml(String s) {
    final t = s.trimLeft().toLowerCase();
    return t.startsWith('<!doctype html') ||
        t.startsWith('<html') ||
        (t.contains('<head') && t.contains('<body')) ||
        t.startsWith('<!doctype');
  }

  bool looksLikeRss(String s) {
    final t = s.trimLeft().toLowerCase();
    return t.contains('<rss') || t.contains('<channel') || t.contains('<feed');
  }

  /// RFC822 / RFC1123 dates without pulling `dart:io` (web-friendly).
  DateTime? parseRfc822(String raw) {
    final s = raw.trim();
    final quick = DateTime.tryParse(s);
    if (quick != null) return quick;
    final m = RegExp(
      r'(?:[A-Za-z]{3,9},?\s*)?(\d{1,2})\s+([A-Za-z]{3,9})\s+(\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|[A-Za-z]{1,5})?',
    ).firstMatch(s);
    if (m == null) return null;
    const months = {
      'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
      'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
    };
    final day = int.tryParse(m.group(1)!) ?? 1;
    final month = months[m.group(2)!.toLowerCase().substring(0, 3)] ?? 1;
    final year = int.tryParse(m.group(3)!) ?? 1970;
    final hour = int.tryParse(m.group(4)!) ?? 0;
    final minute = int.tryParse(m.group(5)!) ?? 0;
    final second = int.tryParse(m.group(6) ?? '0') ?? 0;
    var dt = DateTime.utc(year, month, day, hour, minute, second);
    final tz = m.group(7);
    if (tz != null && RegExp(r'^[+-]\d{4}$').hasMatch(tz)) {
      final sign = tz.startsWith('-') ? -1 : 1;
      final hh = int.tryParse(tz.substring(1, 3)) ?? 0;
      final mm = int.tryParse(tz.substring(3, 5)) ?? 0;
      dt = dt.subtract(Duration(minutes: sign * (hh * 60 + mm)));
    }
    return dt;
  }
}

extension _FirstOrNull<E> on Iterable<E> {
  E? get firstOrNull => isEmpty ? null : first;
}
