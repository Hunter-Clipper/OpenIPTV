// The one-time "Help improve OpenIPTV?" question (#150). Shown once to people
// who update (from the app's main screen) and once in the setup wizard for
// new installs. Either button is a final answer; it never asks again, and
// Settings → Advanced → Anonymous Reports changes it any time.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/shared/widgets/tv_focusable.dart';
import 'package:open_iptv/shared/widgets/tv_keep_focus.dart';
import 'package:open_iptv/telemetry/consent.dart';
import 'package:open_iptv/telemetry/telemetry.dart';

/// Asks once. Returns without asking if a choice was already made.
Future<void> askStatsConsentOnce(
    BuildContext context, ProviderContainer container) async {
  // Crash reports are a native-app feature (they need the device's file
  // storage); the browser version never asks, and Settings hides the row.
  if (kIsWeb) return;
  // Test builds only: --dart-define=OPENIPTV_FORCE_STATS_PROMPT=true shows the
  // question again so the prompt can be checked on a device that already
  // answered it.
  const force = bool.fromEnvironment('OPENIPTV_FORCE_STATS_PROMPT');
  if (!force && await readStatsChoice() != StatsChoice.unset) return;
  if (!context.mounted) return;
  final l10n = AppLocalizations.of(context);
  final yes = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => TvKeepFocus(
        child: AlertDialog(
      title: Text(l10n.consentTitle),
      scrollable: true,
      content: Text(l10n.consentBody),
      actions: [
        // "No Thanks" has focus first so a stray OK press never opts in.
        TvActivatable(
          autofocus: true,
          onTap: () => Navigator.of(ctx).pop(false),
          builder: (onTap) =>
              TextButton(onPressed: onTap, child: Text(l10n.consentNoThanks)),
        ),
        TvActivatable(
          onTap: () => Navigator.of(ctx).pop(true),
          builder: (onTap) =>
              FilledButton(onPressed: onTap, child: Text(l10n.consentTurnOn)),
        ),
      ],
    )),
  );
  final choice = yes == true ? StatsChoice.on : StatsChoice.off;
  await Telemetry.setChoice(choice);
  container.read(statsChoiceProvider.notifier).state = choice;
}
