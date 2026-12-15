/// Каталог готовых волн KFB (`GET /api/wave/catalog`).
///
/// Карточка — пресет: UI рисует название/палитру, а тап запускает обычную
/// волну через `wave/continue` с `play.body` (жёсткая эпоха, пилюли, card_id).
class BrainCatalog {
  final int version;
  final String generatedAt;
  final List<BrainCatalogSection> sections;

  const BrainCatalog({
    required this.version,
    required this.generatedAt,
    required this.sections,
  });

  bool get isEmpty => sections.every((s) => s.cards.isEmpty);

  static BrainCatalog? fromJson(Map<String, dynamic> json) {
    final raw = json['sections'];
    if (raw is! List) return null;
    final sections = <BrainCatalogSection>[];
    for (final s in raw) {
      if (s is! Map) continue;
      final sec = BrainCatalogSection.fromJson(Map<String, dynamic>.from(s));
      if (sec != null) sections.add(sec);
    }
    return BrainCatalog(
      version: json['version'] is num ? (json['version'] as num).toInt() : 0,
      generatedAt: (json['generated_at'] ?? '').toString(),
      sections: sections,
    );
  }
}

class BrainCatalogSection {
  final String id;
  final String title;
  final List<BrainCatalogCard> cards;

  const BrainCatalogSection({
    required this.id,
    required this.title,
    required this.cards,
  });

  static BrainCatalogSection? fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString();
    if (id.isEmpty) return null;
    final raw = json['cards'];
    final cards = <BrainCatalogCard>[];
    if (raw is List) {
      for (final c in raw) {
        if (c is! Map) continue;
        final card = BrainCatalogCard.fromJson(Map<String, dynamic>.from(c));
        if (card != null) cards.add(card);
      }
    }
    return BrainCatalogSection(
      id: id,
      title: (json['title'] ?? id).toString(),
      cards: cards,
    );
  }
}

class BrainCatalogCard {
  final String id;
  final String title;
  final String subtitle;
  final String icon;
  final String paletteFrom;
  final String paletteTo;
  final bool ready;
  final int? available;
  final Map<String, dynamic> playBody;
  final Map<String, dynamic>? playlistBody;
  final Map<String, dynamic>? snapshot;

  const BrainCatalogCard({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.paletteFrom,
    required this.paletteTo,
    required this.ready,
    required this.available,
    required this.playBody,
    required this.playlistBody,
    required this.snapshot,
  });

  String get playlistName {
    final n = (playBody['playlist_name'] ?? '').toString().trim();
    return n.isNotEmpty ? n : 'Волна $title';
  }

  String? get cardId {
    return playBody['card_id']?.toString();
  }

  int? get decade {
    final v = playBody['decade'];
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }

  String? get baseSeed {
    final v = (playBody['base_seed'] ?? '').toString().trim();
    return v.isEmpty ? null : v;
  }

  Map<String, dynamic> get settings {
    final raw = playBody['settings'];
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    return const {
      'mood': '',
      'activity': '',
      'characteristic': '',
      'language': '',
    };
  }

  static BrainCatalogCard? fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString();
    if (id.isEmpty) return null;
    final paletteRaw = json['palette'];
    final palette = paletteRaw is Map
        ? Map<String, dynamic>.from(paletteRaw)
        : const <String, dynamic>{};
    final playRaw = json['play'];
    final play = playRaw is Map
        ? Map<String, dynamic>.from(playRaw)
        : const <String, dynamic>{};
    final bodyRaw = play['body'];
    final playBody = bodyRaw is Map
        ? Map<String, dynamic>.from(bodyRaw)
        : const <String, dynamic>{};
    final plRaw = json['playlist'];
    final pl = plRaw is Map ? Map<String, dynamic>.from(plRaw) : null;
    final plBodyRaw = pl?['body'];
    final playlistBody =
        plBodyRaw is Map ? Map<String, dynamic>.from(plBodyRaw) : null;
    final snapRaw = json['snapshot'];
    final snapshot =
        snapRaw is Map ? Map<String, dynamic>.from(snapRaw) : null;
    final avail = json['available'];
    return BrainCatalogCard(
      id: id,
      title: (json['title'] ?? id).toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      icon: (json['icon'] ?? 'wave').toString(),
      paletteFrom: (palette['from'] ?? '#5b6ee1').toString(),
      paletteTo: (palette['to'] ?? '#2e3b8f').toString(),
      ready: json['ready'] == true,
      available: avail is num ? avail.toInt() : null,
      playBody: playBody,
      playlistBody: pl == null ? null : {...pl, 'body': playlistBody ?? {}},
      snapshot: snapshot,
    );
  }
}
