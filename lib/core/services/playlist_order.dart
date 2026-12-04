// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:open_iptv/core/models/source.dart';

/// [sources] in the user's chosen [order] (a list of playlist ids). Playlists
/// that are not in [order] (added since it was saved) keep their original
/// relative order after the ordered ones; ids in [order] that no longer exist
/// are ignored.
List<Source> orderSources(List<Source> sources, List<String> order) {
  final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
  final known = [
    for (final s in sources)
      if (rank.containsKey(s.id)) s,
  ]..sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
  return [
    ...known,
    for (final s in sources)
      if (!rank.containsKey(s.id)) s,
  ];
}

/// [ids] with [id] moved [delta] places (negative = towards the top), kept
/// inside the list. Returns the list unchanged if [id] is not in it.
List<String> moveInOrder(List<String> ids, String id, int delta) {
  final from = ids.indexOf(id);
  if (from < 0) return List.of(ids);
  final to = (from + delta).clamp(0, ids.length - 1);
  final out = List.of(ids)..removeAt(from);
  out.insert(to, id);
  return out;
}

/// Playlist ids sorted by name, ignoring case (ties keep their order).
List<String> idsSortedByName(List<Source> sources) {
  final sorted = List.of(sources)
    ..sort((a, b) =>
        a.nickname.toLowerCase().compareTo(b.nickname.toLowerCase()));
  return [for (final s in sorted) s.id];
}
