// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:open_iptv/core/models/channel.dart';

/// A profile's own channel order ("My order"): the ids it has arranged, first
/// to last. Channels that are not listed (new ones, or ones never arranged)
/// follow in the provider's order, so nothing ever disappears.
List<Channel> applyChannelOrder(List<Channel> channels, List<String> order) {
  if (order.isEmpty) return channels;
  final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
  final listed = <Channel>[];
  final rest = <Channel>[];
  for (final c in channels) {
    (rank.containsKey(c.id) ? listed : rest).add(c);
  }
  listed.sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
  return [...listed, ...rest];
}

/// The new saved order after the user arranged [arranged] (the channels of one
/// category, top to bottom).
///
/// Channels in [arranged] that were already in [order] keep to the slots they
/// held, so arranging one category does not disturb the order the user set in
/// another. Any that were not listed yet go on the end. The result lists
/// [arranged] in exactly the order given.
List<String> arrangeIntoOrder(List<String> order, List<String> arranged) {
  final wanted = arranged.toSet();
  final slots = <int>[
    for (var i = 0; i < order.length; i++)
      if (wanted.contains(order[i])) i,
  ];
  final next = [...order];
  var used = 0;
  for (final slot in slots) {
    next[slot] = arranged[used++];
  }
  // Channels beyond the old slots go on the end, in order.
  next.addAll(arranged.skip(used));
  // A repeated id keeps only its first place.
  final seen = <String>{};
  return [
    for (final id in next)
      if (seen.add(id)) id,
  ];
}

/// Moves the item at [from] to [to] (both indexes into [list]).
List<T> moveItem<T>(List<T> list, int from, int to) {
  if (from == to || from < 0 || from >= list.length) return list;
  final target = to.clamp(0, list.length - 1);
  final out = [...list];
  final item = out.removeAt(from);
  out.insert(target, item);
  return out;
}
