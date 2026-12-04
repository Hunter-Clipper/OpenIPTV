// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/core/models/source.dart';
import 'package:open_iptv/core/services/playlist_order.dart';

Source src(String id, String name) =>
    Source(id: id, nickname: name, type: SourceType.m3u);

void main() {
  final a = src('a', 'Zebra');
  final b = src('b', 'apple');
  final c = src('c', 'Mango');

  List<String> ids(List<Source> l) => [for (final s in l) s.id];

  group('orderSources', () {
    test('no saved order keeps the original order', () {
      expect(ids(orderSources([a, b, c], const [])), ['a', 'b', 'c']);
    });

    test('follows the saved order', () {
      expect(ids(orderSources([a, b, c], ['c', 'a', 'b'])), ['c', 'a', 'b']);
    });

    test('playlists added since come last, in their own order', () {
      expect(ids(orderSources([a, b, c], ['b'])), ['b', 'a', 'c']);
    });

    test('removed playlists in the saved order are ignored', () {
      expect(ids(orderSources([a, c], ['x', 'c', 'y', 'a'])), ['c', 'a']);
    });
  });

  group('moveInOrder', () {
    test('moves up and down by one', () {
      expect(moveInOrder(['a', 'b', 'c'], 'c', -1), ['a', 'c', 'b']);
      expect(moveInOrder(['a', 'b', 'c'], 'a', 1), ['b', 'a', 'c']);
    });

    test('stays inside the list', () {
      expect(moveInOrder(['a', 'b', 'c'], 'a', -1), ['a', 'b', 'c']);
      expect(moveInOrder(['a', 'b', 'c'], 'c', 1), ['a', 'b', 'c']);
      expect(moveInOrder(['a', 'b', 'c'], 'b', -9), ['b', 'a', 'c']);
    });

    test('an unknown id changes nothing, and the input is not modified', () {
      final input = ['a', 'b'];
      expect(moveInOrder(input, 'zzz', 1), ['a', 'b']);
      moveInOrder(input, 'a', 1);
      expect(input, ['a', 'b']);
    });
  });

  test('idsSortedByName ignores case', () {
    expect(idsSortedByName([a, b, c]), ['b', 'c', 'a']);
  });
}
