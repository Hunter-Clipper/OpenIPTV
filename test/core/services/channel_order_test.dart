// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/services/channel_order.dart';

Channel ch(String id, int n) => Channel(
    id: id,
    sourceId: 's',
    name: id,
    streamUrl: 'http://x/$id',
    sortOrder: n,
  );

void main() {
  final all = [ch('a', 0), ch('b', 1), ch('c', 2), ch('d', 3)];

  test('no order leaves the list alone', () {
    expect(applyChannelOrder(all, const []).map((c) => c.id), 'abcd'.split(''));
  });

  test('listed channels come first, the rest follow in provider order', () {
    final out = applyChannelOrder(all, ['c', 'a']);
    expect(out.map((c) => c.id), ['c', 'a', 'b', 'd']);
  });

  test('ids that no longer exist are ignored', () {
    final out = applyChannelOrder(all, ['zzz', 'b']);
    expect(out.map((c) => c.id), ['b', 'a', 'c', 'd']);
  });

  test('arranging a first time lists them in the given order', () {
    expect(arrangeIntoOrder(const [], ['c', 'a']), ['c', 'a']);
  });

  test('already listed channels keep their slots', () {
    // Order is x, a, y, b. Arrange {a, b} as b then a: slots 1 and 3.
    expect(arrangeIntoOrder(['x', 'a', 'y', 'b'], ['b', 'a']),
        ['x', 'b', 'y', 'a']);
  });

  test('new channels go on the end', () {
    expect(arrangeIntoOrder(['x', 'a'], ['n', 'a', 'm']),
        ['x', 'n', 'a', 'm']);
  });

  test('the arranged channels end up in the given order', () {
    final next = arrangeIntoOrder(['p', 'q', 'a', 'r', 'b', 'c'], ['c', 'a', 'b', 'n']);
    final inOrder = next.where({'c', 'a', 'b', 'n'}.contains).toList();
    expect(inOrder, ['c', 'a', 'b', 'n']);
    expect(next.where({'p', 'q', 'r'}.contains), ['p', 'q', 'r']);
  });

  test('moveItem', () {
    expect(moveItem([1, 2, 3, 4], 0, 2), [2, 3, 1, 4]);
    expect(moveItem([1, 2, 3, 4], 3, 0), [4, 1, 2, 3]);
    expect(moveItem([1, 2, 3], 1, 99), [1, 3, 2]);
    expect(moveItem([1, 2, 3], 5, 0), [1, 2, 3]);
  });
}
