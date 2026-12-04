// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_iptv/core/models/channel.dart';
import 'package:open_iptv/core/models/programme.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/features/live_tv/catchup_launcher.dart';
import 'package:open_iptv/features/live_tv/channel_list_screen.dart';
import 'package:open_iptv/shared/widgets/empty_state_view.dart';
import 'package:open_iptv/shared/widgets/settings_group.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:open_iptv/ui/platform_helper.dart';

import 'programme_reminders.dart';
import 'reminders_providers.dart';

/// Where a reminder's programme is, compared with [now].
enum ReminderPhase { upcoming, onNow, finished }

ReminderPhase reminderPhase(ProgrammeReminder r, DateTime now) =>
    !r.start.isAfter(now)
        ? (r.end.isAfter(now) ? ReminderPhase.onNow : ReminderPhase.finished)
        : ReminderPhase.upcoming;

/// "Today", "Tomorrow", "Yesterday", else a short weekday and date.
String reminderDayLabel(DateTime start, DateTime now, String locale) {
  final s = start.toLocal();
  final n = now.toLocal();
  final days = DateTime(s.year, s.month, s.day)
      .difference(DateTime(n.year, n.month, n.day))
      .inDays;
  return switch (days) {
    0 => 'Today',
    1 => 'Tomorrow',
    -1 => 'Yesterday',
    _ => DateFormat.MMMEd(locale).format(s),
  };
}

/// Settings → Reminders: the programmes the user asked to be told about,
/// soonest first. OK opens the channel (or catch-up once it has aired).
class RemindersScreen extends ConsumerWidget {
  const RemindersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reminders = ref.watch(programmeRemindersProvider);
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(title: const Text('Reminders')),
      body: reminders.isEmpty
          ? const EmptyStateView(
              icon: Icons.notifications_none_rounded,
              title: 'No reminders yet',
              message: 'In the TV guide, hold OK on a programme that has not '
                  'started and choose Remind me. You get a notification '
                  'shortly before it begins.',
            )
          : TvFollowFocus(
              focusFirst: true,
              child: ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  if (PlatformHelper.isTVDevice)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
                      child: Text(
                        'Press OK to open a programme\'s channel. '
                        'Hold OK to remove a reminder.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  SettingsGroup(
                    title: '',
                    children: [
                      for (var i = 0; i < reminders.length; i++)
                        _ReminderTile(
                          reminder: reminders[i],
                          now: now,
                          autofocus: i == 0,
                        ),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}

class _ReminderTile extends ConsumerWidget {
  const _ReminderTile({
    required this.reminder,
    required this.now,
    required this.autofocus,
  });

  final ProgrammeReminder reminder;
  final DateTime now;
  final bool autofocus;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final db = ref.read(appDatabaseProvider);
    final channel = await db.getChannelById(reminder.channelId);
    if (!context.mounted) return;
    if (channel == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('That channel is no longer in your playlist.')));
      return;
    }
    final phase = reminderPhase(reminder, DateTime.now());
    if (phase == ReminderPhase.finished && _canCatchUp(channel)) {
      final source = await db.getSourceById(channel.sourceId);
      if (!context.mounted) return;
      if (source != null) {
        await launchCatchup(
          context: context,
          ref: ref,
          channel: channel,
          source: source,
          programme: Programme(
            channelId: reminder.channelId,
            start: reminder.start,
            end: reminder.end,
            title: reminder.title,
          ),
          replace: false,
        );
        return;
      }
    }
    playLiveChannel(context, ref, channel);
  }

  bool _canCatchUp(Channel c) =>
      c.hasCatchup &&
      c.streamId != null &&
      DateTime.now().difference(reminder.start) <=
          Duration(days: c.catchupDays);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final phase = reminderPhase(reminder, now);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(reminder.start.toLocal()),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
    final when = '${reminderDayLabel(reminder.start, now, locale)} · $time';
    final (label, color) = switch (phase) {
      ReminderPhase.upcoming => ('Upcoming', theme.colorScheme.primary),
      ReminderPhase.onNow => ('On now', theme.colorScheme.tertiary),
      ReminderPhase.finished => (
          'Finished',
          theme.colorScheme.onSurfaceVariant
        ),
    };
    void remove() =>
        ref.read(programmeRemindersProvider.notifier).remove(reminder.id);
    return TvFocusable(
      wrapsGesture: false,
      autofocus: autofocus,
      onTap: () => _open(context, ref),
      // Hold OK: remove it (a remote can't reach the cross).
      onLongPress: remove,
      child: ListTile(
        leading: IconBadge(
          icon: phase == ReminderPhase.finished
              ? Icons.history_rounded
              : Icons.notifications_active_outlined,
        ),
        title:
            Text(reminder.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text.rich(
          TextSpan(children: [
            TextSpan(
                text: label,
                style: TextStyle(color: color, fontWeight: FontWeight.w600)),
            TextSpan(text: ' · ${reminder.channelName} · $when'),
          ]),
          style: theme.textTheme.bodySmall,
        ),
        trailing: IconButton(
          tooltip: 'Remove reminder',
          icon: const Icon(Icons.close_rounded),
          onPressed: () =>
              ref.read(programmeRemindersProvider.notifier).remove(reminder.id),
        ),
        onTap: () => _open(context, ref),
      ),
    );
  }
}
