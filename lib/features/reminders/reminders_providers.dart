// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'programme_reminders.dart';

/// Turns the background check on or off to match the list. A provider so
/// tests can swap out WorkManager.
final reminderRegistrationProvider =
    Provider<Future<void> Function(List<ProgrammeReminder>)>(
        (ref) => syncProgrammeReminderRegistration);

/// The reminders the user has set, soonest first. Changes are saved at once
/// and the background check follows the list.
final programmeRemindersProvider =
    NotifierProvider<ProgrammeRemindersNotifier, List<ProgrammeReminder>>(
        ProgrammeRemindersNotifier.new);

/// Ids of the reminders, for cheap "is this one set?" checks in the guide.
final reminderIdsProvider = Provider<Set<String>>((ref) => {
      for (final r in ref.watch(programmeRemindersProvider)) r.id,
    });

class ProgrammeRemindersNotifier extends Notifier<List<ProgrammeReminder>> {
  @override
  List<ProgrammeReminder> build() {
    unawaited(_load());
    return const [];
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final tidy = tidyReminders(
        decodeReminders(p.getString(kProgrammeRemindersPref)), DateTime.now());
    // A reminder set before the list finished loading is kept.
    final merged = {
      for (final r in tidy) r.id: r,
      for (final r in state) r.id: r,
    };
    state = tidyReminders(merged.values, DateTime.now());
    await _sync();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(kProgrammeRemindersPref, encodeReminders(state));
    await _sync();
  }

  Future<void> _sync() async {
    try {
      await ref.read(reminderRegistrationProvider)(state);
    } catch (_) {
      // The reminder list itself is saved; the next start registers again.
    }
  }

  bool isSet(String channelId, DateTime start) =>
      state.any((r) => r.id == reminderId(channelId, start));

  Future<void> add(ProgrammeReminder reminder) {
    if (state.any((r) => r.id == reminder.id)) return Future.value();
    state = tidyReminders([...state, reminder], DateTime.now());
    return _save();
  }

  Future<void> remove(String id) {
    if (!state.any((r) => r.id == id)) return Future.value();
    state = [
      for (final r in state)
        if (r.id != id) r
    ];
    return _save();
  }

  /// Sets the reminder if it isn't, removes it if it is.
  Future<void> toggle(ProgrammeReminder reminder) =>
      isSet(reminder.channelId, reminder.start)
          ? remove(reminder.id)
          : add(reminder);
}
