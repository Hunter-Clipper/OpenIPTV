// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/app.dart';

void main() {
  testWidgets('OpenIPTVApp smoke test', (WidgetTester tester) async {
    // Verify the root widget mounts without throwing.
    // Full integration tests require a real DB and prefs; this guards
    // against missing-widget-class regressions at the entry point.
    expect(() => const OpenIPTVApp(), returnsNormally);
  });
}
