// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_iptv/features/reminders/programme_reminders.dart';
import 'package:open_iptv/l10n/app_languages.dart';
import 'package:open_iptv/features/reminders/reminders_providers.dart';
import 'package:open_iptv/features/reminders/reminders_screen.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

ProgrammeReminder rem(String ch, DateTime start,
        {int minutes = 60, String title = 'News'}) =>
    ProgrammeReminder(
      channelId: ch,
      channelName: 'Channel $ch',
      title: title,
      start: start.toUtc(),
      end: start.toUtc().add(Duration(minutes: minutes)),
    );

void main() {
  final now = DateTime.utc(2030, 1, 10, 20);
  setUpAll(() => initializeDateFormatting('en'));

  group('storage format', () {
    test('round-trips', () {
      final list = [rem('a', now.add(const Duration(hours: 1)))];
      final back = decodeReminders(encodeReminders(list));
      expect(back.single.id, list.single.id);
      expect(back.single.title, 'News');
      expect(back.single.start, list.single.start);
      expect(back.single.end, list.single.end);
    });

    test('one id per channel and start', () {
      final s = now.add(const Duration(hours: 1));
      expect(rem('a', s).id, rem('a', s, title: 'Other').id);
      expect(rem('a', s).id, isNot(rem('b', s).id));
      expect(rem('a', s).id, isNot(rem('a', s.add(const Duration(minutes: 1))).id));
    });

    test('garbage reads as empty, one bad entry is skipped', () {
      expect(decodeReminders(null), isEmpty);
      expect(decodeReminders(''), isEmpty);
      expect(decodeReminders('not json'), isEmpty);
      final good = encodeReminders([rem('a', now)]);
      final mixed = good.replaceFirst('[', '[{"channelId":1},');
      expect(decodeReminders(mixed), hasLength(1));
    });
  });

  group('tidyReminders', () {
    test('sorts by start and drops what ended over a day ago', () {
      final old = rem('old', now.subtract(const Duration(days: 2)));
      final recent = rem('recent', now.subtract(const Duration(hours: 5)));
      final later = rem('later', now.add(const Duration(hours: 3)));
      final soon = rem('soon', now.add(const Duration(hours: 1)));
      final out = tidyReminders([later, old, soon, recent], now);
      expect(out.map((r) => r.channelId), ['recent', 'soon', 'later']);
    });

    test('keeps a programme that ended just inside the window', () {
      final r = rem('a', now.subtract(const Duration(hours: 24)), minutes: 60);
      // ended 23 h ago
      expect(tidyReminders([r], now), hasLength(1));
    });
  });

  group('dueProgrammeReminders', () {
    const lead = Duration(minutes: 20);
    test('only programmes starting within the lead', () {
      final soon = rem('soon', now.add(const Duration(minutes: 10)));
      final edge = rem('edge', now.add(lead));
      final far = rem('far', now.add(const Duration(minutes: 21)));
      final started = rem('started', now.subtract(const Duration(minutes: 1)));
      final at = rem('at', now);
      final due = dueProgrammeReminders(
          [soon, edge, far, started, at], now, {}, lead: lead);
      expect(due.map((r) => r.channelId), ['soon', 'edge']);
    });

    test('never announces the same one twice', () {
      final soon = rem('soon', now.add(const Duration(minutes: 10)));
      expect(dueProgrammeReminders([soon], now, {soon.id}, lead: lead),
          isEmpty);
    });
  });

  group('reminder screen helpers', () {
    test('phase', () {
      final upcoming = rem('a', now.add(const Duration(minutes: 5)));
      final onNow = rem('a', now.subtract(const Duration(minutes: 5)));
      final done = rem('a', now.subtract(const Duration(hours: 3)));
      expect(reminderPhase(upcoming, now), ReminderPhase.upcoming);
      expect(reminderPhase(onNow, now), ReminderPhase.onNow);
      expect(reminderPhase(done, now), ReminderPhase.finished);
    });

    test('day label', () {
      final n = DateTime(2030, 1, 10, 20);
      expect(reminderDayLabel(DateTime(2030, 1, 10, 23), n, 'en'), 'Today');
      expect(reminderDayLabel(DateTime(2030, 1, 11, 1), n, 'en'), 'Tomorrow');
      expect(reminderDayLabel(DateTime(2030, 1, 9, 22), n, 'en'), 'Yesterday');
      expect(reminderDayLabel(DateTime(2030, 1, 14, 9), n, 'en'), 'Mon, Jan 14');
    });
  });

  group('notifier', () {
    late List<List<ProgrammeReminder>> registrations;
    ProviderContainer make() {
      registrations = [];
      final c = ProviderContainer(overrides: [
        reminderRegistrationProvider.overrideWithValue((l) async {
          registrations.add(List.of(l));
        }),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

    test('add saves, registers and survives a restart', () async {
      SharedPreferences.setMockInitialValues({});
      final c = make();
      c.read(programmeRemindersProvider);
      await settle();
      final soon = DateTime.now().add(const Duration(hours: 2));
      await c.read(programmeRemindersProvider.notifier).add(rem('a', soon));
      expect(c.read(programmeRemindersProvider), hasLength(1));
      expect(registrations.last, hasLength(1));

      final c2 = make();
      c2.read(programmeRemindersProvider);
      await settle();
      expect(c2.read(programmeRemindersProvider).single.channelId, 'a');
      expect(c2.read(reminderIdsProvider), contains(rem('a', soon).id));
    });

    test('adding twice keeps one; toggle adds then removes', () async {
      SharedPreferences.setMockInitialValues({});
      final c = make();
      c.read(programmeRemindersProvider);
      await settle();
      final n = c.read(programmeRemindersProvider.notifier);
      final r = rem('a', DateTime.now().add(const Duration(hours: 2)));
      await n.add(r);
      await n.add(r);
      expect(c.read(programmeRemindersProvider), hasLength(1));
      await n.toggle(r);
      expect(c.read(programmeRemindersProvider), isEmpty);
      expect(n.isSet('a', r.start), isFalse);
      await n.toggle(r);
      expect(n.isSet('a', r.start), isTrue);
      // The list is empty of upcoming work again after a removal.
      await n.remove(r.id);
      expect(registrations.last, isEmpty);
    });

    test('old finished programmes are tidied away on load', () async {
      final old = rem('old', DateTime.now().subtract(const Duration(days: 3)));
      final fresh = rem('fresh', DateTime.now().add(const Duration(hours: 1)));
      SharedPreferences.setMockInitialValues(
          {kProgrammeRemindersPref: encodeReminders([old, fresh])});
      final c = make();
      c.read(programmeRemindersProvider);
      await settle();
      expect(c.read(programmeRemindersProvider).map((r) => r.channelId),
          ['fresh']);
    });

    test('a failing background registration does not lose the reminder',
        () async {
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer(overrides: [
        reminderRegistrationProvider
            .overrideWithValue((_) async => throw StateError('no plugin')),
      ]);
      addTearDown(c.dispose);
      c.read(programmeRemindersProvider);
      await settle();
      final r = rem('a', DateTime.now().add(const Duration(hours: 2)));
      await c.read(programmeRemindersProvider.notifier).add(r);
      expect(c.read(programmeRemindersProvider), hasLength(1));
      final p = await SharedPreferences.getInstance();
      expect(decodeReminders(p.getString(kProgrammeRemindersPref)), hasLength(1));
    });
  });

  group('RemindersScreen', () {
    Future<ProviderContainer> pump(WidgetTester t, List<ProgrammeReminder> initial) async {
      SharedPreferences.setMockInitialValues(
          {kProgrammeRemindersPref: encodeReminders(initial)});
      final c = ProviderContainer(overrides: [
        reminderRegistrationProvider.overrideWithValue((_) async {}),
      ]);
      addTearDown(c.dispose);
      await t.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: RemindersScreen(),
        ),
      ));
      await t.pump(const Duration(milliseconds: 50));
      await t.pump();
      return c;
    }

    testWidgets('empty list explains how to add one', (t) async {
      await pump(t, const []);
      expect(find.text('No reminders yet'), findsOneWidget);
      expect(find.textContaining('Remind me'), findsOneWidget);
    });

    testWidgets('lists reminders soonest first and removes one', (t) async {
      final a = rem('a', DateTime.now().add(const Duration(hours: 5)),
          title: 'Late Film');
      final b = rem('b', DateTime.now().add(const Duration(hours: 1)),
          title: 'Early News');
      final c = await pump(t, [a, b]);
      final early = t.getTopLeft(find.text('Early News')).dy;
      final late = t.getTopLeft(find.text('Late Film')).dy;
      expect(early, lessThan(late));
      expect(find.textContaining('Upcoming'), findsNWidgets(2));

      await t.tap(find.byTooltip('Remove reminder').first);
      await t.pump();
      await t.pump();
      expect(find.text('Early News'), findsNothing);
      expect(find.text('Late Film'), findsOneWidget);
      expect(c.read(programmeRemindersProvider), hasLength(1));
    });

    testWidgets('marks what is on now and what has finished', (t) async {
      final onNow = rem('a', DateTime.now().subtract(const Duration(minutes: 10)),
          title: 'Live Show');
      final done = rem('b', DateTime.now().subtract(const Duration(hours: 4)),
          title: 'Old Show');
      await pump(t, [onNow, done]);
      expect(find.textContaining('On now'), findsOneWidget);
      expect(find.textContaining('Finished'), findsOneWidget);
    });
  });
}
