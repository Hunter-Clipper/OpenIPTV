// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/core/services/storage_cache.dart';

void main() {
  final t = DateTime(2026, 1, 1);
  CachedFile f(String n, int b, int day) =>
      CachedFile(n, b, t.add(Duration(days: day)));

  test('nothing is dropped when it fits', () {
    expect(filesToPrune([f('a', 10, 0), f('b', 10, 1)], 20), isEmpty);
  });

  test('drops the least recently used first until it fits', () {
    final drop = filesToPrune([f('new', 50, 3), f('old', 50, 1), f('mid', 50, 2)], 100);
    expect(drop.map((x) => x.path), ['old']);
  });

  test('can drop several', () {
    final drop = filesToPrune([f('a', 40, 1), f('b', 40, 2), f('c', 40, 3)], 50);
    expect(drop.map((x) => x.path), ['a', 'b']);
  });

  test('formatBytes', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(2048), '2 KB');
    expect(formatBytes(5 << 20), '5.0 MB');
    expect(formatBytes(3 << 30), '3.0 GB');
  });
}
