// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/shared/widgets/friendly_error_widget.dart';

class _Boom extends StatelessWidget {
  const _Boom();

  @override
  Widget build(BuildContext context) => throw StateError('boom');
}

void main() {
  late ErrorWidgetBuilder original;

  setUp(() {
    original = ErrorWidget.builder;
    ErrorWidget.builder = friendlyErrorWidget;
  });
  tearDown(() => ErrorWidget.builder = original);

  testWidgets('a widget that fails shows a plain message, not a grey box',
      (t) async {
    await t.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: SizedBox(width: 360, height: 200, child: _Boom())),
    ));
    expect(t.takeException(), isA<StateError>());
    expect(find.text('Something went wrong here.'), findsOneWidget);
    expect(find.textContaining('update OpenIPTV'), findsOneWidget);
    // Nothing technical leaks into the screen.
    expect(find.textContaining('boom'), findsNothing);
    expect(find.textContaining('StateError'), findsNothing);
  });

  testWidgets('a small slot gets just a mark, without overflowing', (t) async {
    await t.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: SizedBox(width: 60, height: 40, child: _Boom())),
    ));
    expect(t.takeException(), isA<StateError>());
    expect(find.text('!'), findsOneWidget);
    expect(find.text('Something went wrong here.'), findsNothing);
  });

  testWidgets('works where the height is unbounded (inside a list)',
      (t) async {
    await t.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(),
        child: _InList(),
      ),
    ));
    expect(t.takeException(), isA<StateError>());
    expect(find.text('Something went wrong here.'), findsOneWidget);
  });

  testWidgets('stays narrow where the width is unlimited (a side rail)',
      (t) async {
    await t.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Row(children: [_Boom()]),
    ));
    expect(t.takeException(), isA<StateError>());
    final box = find
        .ancestor(
            of: find.text('Something went wrong here.'),
            matching: find.byType(DecoratedBox))
        .first;
    expect(t.getSize(box).width, lessThanOrEqualTo(280));
    expect(find.textContaining('update OpenIPTV'), findsOneWidget);
  });

  testWidgets('needs no Theme or Localizations above it', (t) async {
    // A bare WidgetsApp-less tree: only Directionality, as above.
    await t.pumpWidget(const Directionality(
      textDirection: TextDirection.rtl,
      child: Center(child: SizedBox(width: 300, height: 150, child: _Boom())),
    ));
    expect(t.takeException(), isA<StateError>());
    expect(find.text('Something went wrong here.'), findsOneWidget);
  });
}

class _InList extends StatelessWidget {
  const _InList();

  @override
  Widget build(BuildContext context) => ListView(
        children: const [SizedBox(height: 20), _Boom(), SizedBox(height: 20)],
      );
}
