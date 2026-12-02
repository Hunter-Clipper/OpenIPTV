import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/models/profile.dart';
import 'package:open_iptv/core/models/source.dart';
import 'package:open_iptv/core/services/channel_customisation.dart';
import 'package:open_iptv/core/services/channel_order.dart';
import 'package:open_iptv/core/services/organizer_server.dart';
import 'package:open_iptv/core/services/playlist_order.dart';

/// Everything the organiser page reads, gathered in one place so the
/// conversion to and from the page is plain, testable functions.
class OrganizerData {
  const OrganizerData({
    required this.profile,
    required this.custom,
    required this.playlistOrder,
    required this.sources,
    required this.channels,
    required this.sort,
    this.tidy = _same,
  });

  static String _same(String s) => s;

  final Profile profile;
  final ChannelCustom custom;
  final List<String> playlistOrder;
  final List<Source> sources;

  /// Every channel, hidden ones included, in the provider's order.
  final List<Channel> channels;

  /// 'provider' | 'az' | 'custom'.
  final String sort;

  /// The app's own tidying of a provider name (what the TV shows when the
  /// user has not renamed it).
  final String Function(String) tidy;
}

/// What a saved draft changes. Null means "leave it alone".
class OrganizerChanges {
  const OrganizerChanges({
    this.playlistOrder,
    this.categoryOrder,
    this.hiddenCategories,
    this.categoryNames,
    this.custom,
    this.sort,
  });

  final List<String>? playlistOrder;
  final List<String>? categoryOrder;
  final List<String>? hiddenCategories;
  final Map<String, String>? categoryNames;
  final ChannelCustom? custom;
  final String? sort;
}

const _maxName = 200;
const _sorts = {'provider', 'az', 'custom'};

/// A short fingerprint of the arrangement. Changes whenever anything the page
/// can edit changes, so a page loaded before can be told it is out of date.
String organizerRevision(OrganizerData d) => sha1
    .convert(utf8.encode(jsonEncode([
      d.profile.categoryOrder,
      d.profile.hiddenCategories,
      d.profile.categoryNames,
      d.custom.toJson(),
      d.playlistOrder,
      d.sort,
      d.sources.length,
      d.channels.length,
    ])))
    .toString();

/// Categories in the order Live TV shows them, hidden ones included (marked).
List<Map<String, Object?>> organizerCategories(OrganizerData d) {
  final counts = <String, int>{};
  final seen = <String>[];
  for (final c in d.channels) {
    for (final cat in c.categories) {
      if (!counts.containsKey(cat)) seen.add(cat);
      counts[cat] = (counts[cat] ?? 0) + 1;
    }
  }
  var names = seen;
  if (d.sort == 'az') names = [...seen]..sort();
  final order = d.profile.categoryOrder;
  if (order.isNotEmpty) {
    final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
    final listed = names.where(rank.containsKey).toList()
      ..sort((a, b) => rank[a]!.compareTo(rank[b]!));
    names = [...listed, ...names.where((n) => !rank.containsKey(n))];
  }
  final hidden = d.profile.hiddenCategories.toSet();
  return [
    for (final n in names)
      {
        'name': n,
        'label': d.profile.categoryNames[n] ?? d.tidy(n),
        'default': d.tidy(n),
        'hidden': hidden.contains(n),
        'count': counts[n],
      },
  ];
}

Map<String, Object?> organizerOverview(OrganizerData d) => {
      'revision': organizerRevision(d),
      'sort': d.sort,
      'playlists': [
        for (final s in orderSources(d.sources, d.playlistOrder))
          {'id': s.id, 'name': s.nickname},
      ],
      'categories': organizerCategories(d),
      'hasMyOrder': d.custom.order.isNotEmpty,
    };

/// One page of channels for [category] (`''` = every channel, `'Favorites'`),
/// in the order the profile currently sees them.
Map<String, Object?> organizerChannelPage(
  OrganizerData d, {
  required String category,
  required String query,
  required int offset,
  required int limit,
}) {
  Iterable<Channel> list = d.channels;
  if (category == 'Favorites') {
    final favs = d.profile.favoriteChannelIds.toSet();
    list = list.where((c) => favs.contains(c.id));
  } else if (category.isNotEmpty) {
    list = list.where((c) => c.categories.contains(category));
  }
  var out = list.toList();
  if (d.sort == 'az' && d.custom.order.isEmpty) {
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
  out = applyChannelOrder(out, d.custom.order);
  final q = query.toLowerCase();
  if (q.isNotEmpty) {
    out = [
      for (final c in out)
        if (c.name.toLowerCase().contains(q) ||
            d.tidy(c.name).toLowerCase().contains(q) ||
            (d.custom.names[c.id]?.toLowerCase().contains(q) ?? false))
          c,
    ];
  }
  final page = out.skip(offset).take(limit);
  return {
    'total': out.length,
    'channels': [
      for (final c in page)
        {
          'id': c.id,
          'name': d.custom.names[c.id] ?? d.tidy(c.name),
          'default': d.tidy(c.name),
          'original': c.name,
          'hidden': d.custom.hidden.contains(c.id),
        },
    ],
  };
}

/// Turns a draft from the page into the changes to make. Unknown ids and
/// names are ignored, text is trimmed and capped, and nothing in the draft can
/// touch anything the page is not meant to edit.
OrganizerChanges organizerApplyDraft(
    OrganizerData d, Map<String, Object?> draft) {
  final knownCats = <String>{for (final c in d.channels) ...c.categories};
  final knownChannels = {for (final c in d.channels) c.id};
  final knownSources = {for (final s in d.sources) s.id};

  List<String> strings(Object? v, Set<String> known) => [
        if (v is List)
          for (final x in v)
            if (x is String && known.contains(x)) x,
      ];
  String? clean(Object? v) {
    if (v is! String) return null;
    final t = v.trim();
    if (t.isEmpty) return '';
    return t.length > _maxName ? t.substring(0, _maxName) : t;
  }

  List<String>? playlistOrder;
  final pl = draft['playlists'];
  if (pl is Map && pl['order'] is List) {
    playlistOrder = strings(pl['order'], knownSources);
  }

  List<String>? categoryOrder;
  List<String>? hiddenCategories;
  Map<String, String>? categoryNames;
  final cats = draft['categories'];
  if (cats is Map) {
    if (cats['order'] is List) {
      categoryOrder = strings(cats['order'], knownCats);
    }
    if (cats['hidden'] is List) {
      // Keep what was hidden for categories this page cannot see.
      hiddenCategories = [
        ...d.profile.hiddenCategories.where((h) => !knownCats.contains(h)),
        ...strings(cats['hidden'], knownCats),
      ];
    }
    if (cats['names'] is Map) {
      final names = <String, String>{
        for (final e in d.profile.categoryNames.entries)
          if (!knownCats.contains(e.key)) e.key: e.value,
      };
      for (final e in (cats['names'] as Map).entries) {
        final k = e.key;
        final v = clean(e.value);
        if (k is String && knownCats.contains(k) && v != null && v.isNotEmpty && v != k) {
          names[k] = v;
        }
      }
      categoryNames = names;
    }
  }

  ChannelCustom? custom;
  final ch = draft['channels'];
  if (ch is Map) {
    final hidden = {...d.custom.hidden};
    hidden.removeAll(strings(ch['unhide'], knownChannels));
    hidden.addAll(strings(ch['hide'], knownChannels));
    final names = {...d.custom.names};
    if (ch['rename'] is Map) {
      for (final e in (ch['rename'] as Map).entries) {
        final k = e.key;
        final v = clean(e.value);
        if (k is! String || !knownChannels.contains(k) || v == null) continue;
        if (v.isEmpty) {
          names.remove(k);
        } else {
          names[k] = v;
        }
      }
    }
    var order = [...d.custom.order];
    if (ch['arrange'] is List) {
      for (final list in ch['arrange'] as List) {
        final ids = strings(list, knownChannels);
        if (ids.isNotEmpty) order = arrangeIntoOrder(order, ids);
      }
    }
    if (ch['resetOrder'] == true) order = const [];
    custom = ChannelCustom(hidden: hidden, names: names, order: order);
  }

  final sort = draft['sort'];
  return OrganizerChanges(
    playlistOrder: playlistOrder,
    categoryOrder: categoryOrder,
    hiddenCategories: hiddenCategories,
    categoryNames: categoryNames,
    custom: custom,
    sort: sort is String && _sorts.contains(sort) ? sort : null,
  );
}

/// The app side of the organiser: loads the data, applies saved drafts.
class AppOrganizerBackend implements OrganizerBackend {
  AppOrganizerBackend({
    required this.load,
    required this.apply,
    this.afterSave,
  });

  final Future<OrganizerData> Function() load;
  final Future<void> Function(OrganizerChanges changes) apply;
  final void Function()? afterSave;

  OrganizerData? _cache;

  Future<OrganizerData> _data() async => _cache ??= await load();

  @override
  Future<Map<String, Object?>> overview() async {
    _cache = await load(); // A fresh look every time the page asks.
    return organizerOverview(_cache!);
  }

  @override
  Future<Map<String, Object?>> channels({
    required String category,
    required String query,
    required int offset,
    required int limit,
  }) async =>
      organizerChannelPage(await _data(),
          category: category, query: query, offset: offset, limit: limit);

  @override
  Future<OrganizerSaveResult> save(
      Map<String, Object?> draft, String baseRevision) async {
    final current = await load();
    if (organizerRevision(current) != baseRevision) {
      return const OrganizerSaveResult(conflict: true);
    }
    await apply(organizerApplyDraft(current, draft));
    _cache = await load();
    afterSave?.call();
    return OrganizerSaveResult(revision: organizerRevision(_cache!));
  }
}
