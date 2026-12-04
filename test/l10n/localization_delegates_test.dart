// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/l10n/app_languages.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';

/// The bottom navigation bar crashed for people whose language was not
/// English (anonymous crash reports, 0.15.1 onward): the delegates gave the
/// widgets no `MaterialLocalizations` of the type material_ui reads.
void main() {
  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('NavigationBar builds in ${locale.languageCode}', (t) async {
      await t.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            bottomNavigationBar: NavigationBar(
              selectedIndex: 0,
              destinations: const [
                NavigationDestination(icon: Icon(Icons.home), label: 'A'),
                NavigationDestination(icon: Icon(Icons.search), label: 'B'),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byType(NavigationBar), findsOneWidget);
    });
  }

  // Safety net: a language none of the real delegates covers must still give
  // the widgets their labels (in English) rather than crash the bar.
  testWidgets('NavigationBar builds in a language no delegate supports',
      (t) async {
    const odd = Locale('zz');
    await t.pumpWidget(
      MaterialApp(
        locale: odd,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: const [odd],
        home: Scaffold(
          bottomNavigationBar: NavigationBar(
            selectedIndex: 0,
            destinations: const [
              NavigationDestination(icon: Icon(Icons.home), label: 'A'),
              NavigationDestination(icon: Icon(Icons.search), label: 'B'),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    // Debug builds only print a notice that not every delegate covers the
    // language; that is not a failure. Anything else would be.
    expect(t.takeException().toString(),
        contains('not supported by all of its localization delegates'));
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('a shipped language still gets its own words, not the fallback',
      (t) async {
    late MaterialLocalizations l10n;
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(builder: (context) {
          l10n = MaterialLocalizations.of(context);
          return const SizedBox();
        }),
      ),
    );
    expect(l10n.okButtonLabel, 'ACEPTAR');
  });
}
