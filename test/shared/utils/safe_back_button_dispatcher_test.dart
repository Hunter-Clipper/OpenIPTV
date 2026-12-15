// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/shared/utils/safe_back_button_dispatcher.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  GoRouter newRouter() => GoRouter(routes: [
        GoRoute(path: '/', builder: (_, __) => const SizedBox()),
      ]);

  test('go_router throws on Back before its first route is in place', () {
    // The crash the dispatcher guards against (anonymous report, 0.18.2).
    // If this stops throwing, go_router fixed it and the guard can go.
    final router = newRouter();
    addTearDown(router.dispose);
    expect(router.routerDelegate.currentConfiguration.matches, isEmpty);
    expect(router.routerDelegate.popRoute(), throwsStateError);
  });

  test('Back before the first route is ignored instead of crashing', () async {
    final router = newRouter();
    addTearDown(router.dispose);
    final dispatcher = SafeBackButtonDispatcher(router);
    expect(await dispatcher.didPopRoute(), isTrue);
  });

  testWidgets('Back works normally once a route is showing', (tester) async {
    final router = GoRouter(initialLocation: '/a', routes: [
      GoRoute(path: '/a', builder: (_, __) => const Text('A')),
      GoRoute(path: '/b', builder: (_, __) => const Text('B')),
    ]);
    addTearDown(router.dispose);
    final dispatcher = SafeBackButtonDispatcher(router);
    await tester.pumpWidget(MaterialApp.router(
      routeInformationProvider: router.routeInformationProvider,
      routeInformationParser: router.routeInformationParser,
      routerDelegate: router.routerDelegate,
      backButtonDispatcher: dispatcher,
    ));
    await tester.pumpAndSettle();
    unawaited(router.push('/b'));
    await tester.pumpAndSettle();
    expect(find.text('B'), findsOneWidget);

    expect(await dispatcher.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('A'), findsOneWidget);
  });
}
