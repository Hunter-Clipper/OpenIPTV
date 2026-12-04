// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'image_cache_manager.dart';

/// Most the picture cache may hold on disk. The library only caps the number
/// of files; full-size posters can be large, so this caps the bytes too.
const imageCacheLimitBytes = 256 << 20;

/// One file in a cache folder, for choosing what to drop.
class CachedFile {
  const CachedFile(this.path, this.bytes, this.used);
  final String path;
  final int bytes;
  final DateTime used;
}

/// The files to delete so the rest fit in [limit] bytes: least recently used
/// first. Empty when everything already fits.
List<CachedFile> filesToPrune(Iterable<CachedFile> files, int limit) {
  final sorted = files.toList()..sort((a, b) => a.used.compareTo(b.used));
  var total = sorted.fold<int>(0, (sum, f) => sum + f.bytes);
  final drop = <CachedFile>[];
  for (final f in sorted) {
    if (total <= limit) break;
    drop.add(f);
    total -= f.bytes;
  }
  return drop;
}

/// What the app keeps on disk besides the database, in bytes.
class StorageUsage {
  const StorageUsage({
    required this.pictures,
    required this.temporary,
    required this.database,
  });
  final int pictures;
  final int temporary;
  final int database;
}

Future<Directory> _imageDir() async => Directory(
    '${(await getTemporaryDirectory()).path}/${ImageCacheManager.key}');

Future<List<CachedFile>> _listFiles(Directory dir) async {
  if (!await dir.exists()) return const [];
  final out = <CachedFile>[];
  await for (final e in dir.list(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    try {
      final s = await e.stat();
      out.add(CachedFile(e.path, s.size, s.accessed.isAfter(s.modified)
          ? s.accessed
          : s.modified));
    } catch (_) {}
  }
  return out;
}

int _sum(Iterable<CachedFile> f) => f.fold(0, (a, b) => a + b.bytes);

/// Deletes the least recently used pictures until the cache fits
/// [imageCacheLimitBytes]. A picture whose file is gone is simply fetched
/// again the next time it is shown.
Future<int> pruneImageCache({int limit = imageCacheLimitBytes}) async {
  final drop = filesToPrune(await _listFiles(await _imageDir()), limit);
  for (final f in drop) {
    try {
      await File(f.path).delete();
    } catch (_) {}
  }
  return _sum(drop);
}

/// Empties the picture cache.
Future<void> clearImageCache() async {
  try {
    await ImageCacheManager().emptyCache();
  } catch (_) {}
  final dir = await _imageDir();
  if (await dir.exists()) {
    for (final f in await _listFiles(dir)) {
      try {
        await File(f.path).delete();
      } catch (_) {}
    }
  }
}

/// Deletes leftovers in the temporary folder (downloaded updates, guide
/// files) but not the picture cache.
Future<void> clearTemporaryFiles() async {
  final tmp = await getTemporaryDirectory();
  if (!await tmp.exists()) return;
  await for (final e in tmp.list(followLinks: false)) {
    if (e.path.endsWith('/${ImageCacheManager.key}')) continue;
    try {
      await e.delete(recursive: true);
    } catch (_) {}
  }
}

Future<StorageUsage> measureStorage() async {
  final tmp = await getTemporaryDirectory();
  final pictures = _sum(await _listFiles(await _imageDir()));
  final all = _sum(await _listFiles(tmp));
  var db = 0;
  try {
    final docs = await getApplicationDocumentsDirectory();
    db = _sum(await _listFiles(docs));
  } catch (_) {}
  return StorageUsage(
      pictures: pictures,
      temporary: (all - pictures).clamp(0, all),
      database: db);
}

/// "12.3 MB", "850 KB".
String formatBytes(int bytes) {
  if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(1)} GB';
  if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
  if (bytes >= 1 << 10) return '${(bytes / (1 << 10)).round()} KB';
  return '$bytes B';
}
