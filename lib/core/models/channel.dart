// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

class Channel {
  const Channel({
    required this.id,
    required this.sourceId,
    required this.name,
    required this.streamUrl,
    required this.sortOrder,
    this.logoUrl,
    this.groupTitle,
    this.tvgId,
    this.tvgName,
    this.isFavorite = false,
    this.lastWatchedAt,
    this.hasCatchup = false,
    this.catchupDays = 0,
    this.streamId,
  });

  final String id;
  final String sourceId;
  final String name;
  final String? logoUrl;
  final String streamUrl;
  final String? groupTitle;

  /// The categories this channel is listed under. Some playlists (notably
  /// iptv-org) put several in one group-title, separated by ';'
  /// ("Culture;Entertainment;News") — treating that as a single category
  /// produced hundreds of one-channel folders.
  List<String> get categories {
    final parts = (groupTitle ?? '')
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return parts.isEmpty ? const ['Uncategorized'] : parts;
  }

  final String? tvgId;
  final String? tvgName;
  final bool isFavorite;
  final int sortOrder;
  final DateTime? lastWatchedAt;
  // Catch-up (timeshift) support, Xtream sources only — see XtreamClient's
  // buildCatchupUrl(). M3U sources never set these (no standard mechanism).
  final bool hasCatchup;
  final int catchupDays;
  // The raw Xtream numeric stream id, needed to build a catch-up URL later.
  // Null for M3U-sourced channels.
  final String? streamId;

  Channel copyWith({
    String? id,
    String? sourceId,
    String? name,
    String? logoUrl,
    String? streamUrl,
    String? groupTitle,
    String? tvgId,
    String? tvgName,
    bool? isFavorite,
    int? sortOrder,
    DateTime? lastWatchedAt,
    bool? hasCatchup,
    int? catchupDays,
    String? streamId,
  }) {
    return Channel(
      id: id ?? this.id,
      sourceId: sourceId ?? this.sourceId,
      name: name ?? this.name,
      logoUrl: logoUrl ?? this.logoUrl,
      streamUrl: streamUrl ?? this.streamUrl,
      groupTitle: groupTitle ?? this.groupTitle,
      tvgId: tvgId ?? this.tvgId,
      tvgName: tvgName ?? this.tvgName,
      isFavorite: isFavorite ?? this.isFavorite,
      sortOrder: sortOrder ?? this.sortOrder,
      lastWatchedAt: lastWatchedAt ?? this.lastWatchedAt,
      hasCatchup: hasCatchup ?? this.hasCatchup,
      catchupDays: catchupDays ?? this.catchupDays,
      streamId: streamId ?? this.streamId,
    );
  }
}
