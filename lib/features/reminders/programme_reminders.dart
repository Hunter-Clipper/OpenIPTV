// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

/// Task name the shared WorkManager dispatcher routes here.
const kProgrammeReminderTask = 'programmeReminders';

const _kUniqueName = 'openiptv_programme_reminders';
const kProgrammeRemindersPref = 'programme_reminders';
const _kNotified = 'programme_reminders_notified';
const _kChannelId = 'programme_reminders';

/// A reminder fires when a programme is this close to starting. The check
/// runs every 15 minutes, so the heads-up lands between this long and 5
/// minutes before the start.
const programmeReminderLead = Duration(
    minutes: int.fromEnvironment('OPENIPTV_REMINDER_LEAD_MINUTES',
        defaultValue: 20));

/// How long a programme stays in the list after it has finished (long enough
/// to catch it up on a channel that records, then it tidies itself away).
const reminderKeepAfterEnd = Duration(hours: 24);

/// A programme the user wants to be told about, kept on this device.
///
/// Stored as JSON in the shared preferences (not the database) so the
/// background check can read it without opening the encrypted database.
class ProgrammeReminder {
  const ProgrammeReminder({
    required this.channelId,
    required this.channelName,
    required this.title,
    required this.start,
    required this.end,
  });

  final String channelId;
  final String channelName;
  final String title;
  final DateTime start;
  final DateTime end;

  /// One reminder per channel and start time.
  String get id => reminderId(channelId, start);

  Map<String, Object> toJson() => {
        'channelId': channelId,
        'channelName': channelName,
        'title': title,
        'start': start.toUtc().millisecondsSinceEpoch,
        'end': end.toUtc().millisecondsSinceEpoch,
      };

  static ProgrammeReminder fromJson(Map<String, dynamic> j) =>
      ProgrammeReminder(
        channelId: j['channelId'] as String,
        channelName: j['channelName'] as String,
        title: j['title'] as String,
        start:
            DateTime.fromMillisecondsSinceEpoch(j['start'] as int, isUtc: true),
        end: DateTime.fromMillisecondsSinceEpoch(j['end'] as int, isUtc: true),
      );
}

/// The identity of a reminder: the channel and when the programme starts.
String reminderId(String channelId, DateTime start) =>
    '$channelId@${start.toUtc().millisecondsSinceEpoch}';

/// Parses the stored list; anything unreadable is skipped, never thrown.
List<ProgrammeReminder> decodeReminders(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final out = <ProgrammeReminder>[];
    for (final j in jsonDecode(raw) as List) {
      try {
        out.add(ProgrammeReminder.fromJson(j as Map<String, dynamic>));
      } catch (_) {
        // Skip one bad entry, keep the rest.
      }
    }
    return out;
  } catch (_) {
    return const [];
  }
}

String encodeReminders(Iterable<ProgrammeReminder> reminders) =>
    jsonEncode([for (final r in reminders) r.toJson()]);

/// Sorted by start time, dropping programmes that finished more than
/// [keep] ago.
List<ProgrammeReminder> tidyReminders(
  Iterable<ProgrammeReminder> reminders,
  DateTime now, {
  Duration keep = reminderKeepAfterEnd,
}) {
  final cutoff = now.subtract(keep);
  final list = [
    for (final r in reminders)
      if (r.end.isAfter(cutoff)) r,
  ]..sort((a, b) => a.start.compareTo(b.start));
  return list;
}

/// Reminders to announce now: starting within [lead] and not already
/// announced. A programme that has already begun is not announced.
List<ProgrammeReminder> dueProgrammeReminders(
  Iterable<ProgrammeReminder> reminders,
  DateTime now,
  Set<String> notified, {
  Duration lead = programmeReminderLead,
}) =>
    [
      for (final r in reminders)
        if (!notified.contains(r.id) &&
            r.start.isAfter(now) &&
            !r.start.isAfter(now.add(lead)))
          r,
    ];

/// Registers (or cancels) the 15-minute check so it matches the list: on
/// while any programme is still to come, off otherwise. Safe to call
/// whenever the list changes and on every start.
Future<void> syncProgrammeReminderRegistration(
    Iterable<ProgrammeReminder> reminders) async {
  final now = DateTime.now().toUtc();
  final wanted = reminders.any((r) => r.start.isAfter(now));
  if (!wanted) {
    await Workmanager().cancelByUniqueName(_kUniqueName);
    return;
  }
  await Workmanager().registerPeriodicTask(
    _kUniqueName,
    kProgrammeReminderTask,
    frequency: const Duration(minutes: 15),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
}

/// The reminder worker body (runs in WorkManager's background isolate).
Future<bool> runProgrammeReminderCheck() async {
  final p = await SharedPreferences.getInstance();
  await p.reload();
  final reminders = decodeReminders(p.getString(kProgrammeRemindersPref));
  final now = DateTime.now().toUtc();
  final notified = (p.getStringList(_kNotified) ?? const <String>[]).toSet();
  final due = dueProgrammeReminders(reminders, now, notified);
  debugPrint('[OTV-reminders] check: ${reminders.length} reminders, '
      '${due.length} due');
  if (due.isEmpty) return true;

  final plugin = FlutterLocalNotificationsPlugin();
  await plugin.initialize(
      settings: const InitializationSettings(
          android:
              AndroidInitializationSettings('@drawable/ic_stat_open_iptv')));
  await plugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(const AndroidNotificationChannel(
        _kChannelId,
        'Programme reminders',
        description: 'Heads-up before a programme you set a reminder for',
        importance: Importance.defaultImportance,
      ));
  for (final r in due) {
    final mins = r.start.difference(now).inMinutes.clamp(1, 99);
    await plugin.show(
      id: 2000 + (r.id.hashCode & 0xfffff),
      title: '${r.title} starts in $mins min',
      body: r.channelName,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _kChannelId,
          'Programme reminders',
          channelDescription:
              'Heads-up before a programme you set a reminder for',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
        ),
      ),
    );
    notified.add(r.id);
  }
  // Keep the announced list short: only ids that are still reminders.
  final live = reminders.map((r) => r.id).toSet();
  await p.setStringList(_kNotified, notified.where(live.contains).toList());
  return true;
}
