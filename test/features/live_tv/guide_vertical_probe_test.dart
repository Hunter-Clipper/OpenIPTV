// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/features/live_tv/tv_guide_screen.dart';

double probe({
  double fromLeft = 100,
  double fromRight = 400,
  double now = 300,
  double? pin,
}) =>
    guideVerticalProbeX(
      fromLeft: fromLeft,
      fromRight: fromRight,
      timelineLeft: 200,
      timelineWidth: 1000,
      now: now,
      pin: pin,
    );

void main() {
  test('an airing cell with no column yet aims at the now line', () {
    expect(probe(fromLeft: 250, fromRight: 900, now: 300), 300);
  });

  test('the remembered column wins even over a cell that spans now', () {
    // A wide "No guide" cell covers now; the remote was at column 700.
    expect(probe(fromLeft: 100, fromRight: 1700, now: 300, pin: 700), 900);
  });

  test('a cell that started before the left edge still aims at now, '
      'not at its start', () {
    // From starts at 100, left of the timeline (200).
    expect(probe(fromLeft: 100, fromRight: 900, now: 300), 300);
  });

  test('not airing: the remembered column wins over the cell start', () {
    expect(probe(fromLeft: 500, fromRight: 800, now: 300, pin: 150), 350);
  });

  test('now scrolled out of view is ignored even on an airing cell', () {
    // now at 1500 is past the right edge (1200); no column: visible start.
    expect(probe(fromLeft: 100, fromRight: 1700, now: 1500), 201);
  });

  test('a stale column outside the view falls back to the visible start', () {
    expect(probe(fromLeft: 500, fromRight: 800, now: 300, pin: 1500), 501);
    expect(probe(fromLeft: 100, fromRight: 150, now: 300), 201);
  });
}
