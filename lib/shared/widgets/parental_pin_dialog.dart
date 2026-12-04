// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_iptv/core/services/admin_biometric.dart';
import 'package:open_iptv/core/services/parental_service.dart';
import 'package:open_iptv/core/services/profile_service.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:open_iptv/l10n/gen/app_localizations.dart';
import 'package:open_iptv/shared/utils/display_name.dart';
import 'package:open_iptv/shared/widgets/pin_field.dart';

/// Asks for a PIN with the system number keyboard. Returns the entered
/// PIN, or null if the user cancelled.
Future<String?> showParentalPinEntry(BuildContext context, String title,
        {String? message}) =>
    showPinEntryDialog(context, title: title, message: message);

/// Fingerprint / face in place of the admin PIN, when the admin turned it
/// on for this device (profile → Security). [action] is shown under the
/// prompt.
/// [onNotice] gets the reason when the feature had to switch itself off —
/// callers show it inside the PIN box that follows, where it can be read
/// (a snackbar sat behind the dialog and expired unseen).
Future<AdminScanResult> tryAdminBiometric(
  WidgetRef ref,
  String action, {
  void Function(String message)? onNotice,
}) async {
  final prefs = ref.read(appPreferencesProvider).value;
  if (prefs == null) return AdminScanResult.usePin;
  return unlockAdminWithBiometric(
    prefs,
    ref.read(adminBiometricProvider),
    action,
    onNotice: onNotice,
  );
}

/// "Enter admin PIN to unlock X" → "Unlock X", for the biometric prompt.
/// English-only fallback for callers that don't pass an explicit action.
String _actionFrom(String title) {
  const lead = 'Enter admin PIN to ';
  if (!title.startsWith(lead)) return title;
  final rest = title.substring(lead.length);
  return rest.isEmpty ? title : rest[0].toUpperCase() + rest.substring(1);
}

/// Asks for the admin — by fingerprint / face when turned on, else (or on
/// "Use PIN") the admin PIN. Shows an "Incorrect PIN" snackbar on a wrong
/// entry. Returns true only for the admin.
///
/// [action] is the short line under the fingerprint / face prompt ("Unlock
/// Kids"); when null it is derived from the English [title].
Future<bool> promptAdminPin(
    BuildContext context, WidgetRef ref, String title,
    {String? action}) async {
  String? notice;
  switch (await tryAdminBiometric(ref, action ?? _actionFrom(title),
      onNotice: (m) => notice = m)) {
    case AdminScanResult.unlocked:
      return true;
    case AdminScanResult.alreadyShowing:
      return false;
    case AdminScanResult.usePin:
      break;
  }
  if (!context.mounted) return false;
  final pin = await showParentalPinEntry(context, title, message: notice);
  if (pin == null || !context.mounted) return false;
  if (await ref.read(profileServiceProvider).verifyAnyAdminPin(pin)) {
    return true;
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context).pinIncorrect)));
  }
  return false;
}

/// Returns true if [category] may be opened: it is not locked, or the user
/// entered a valid admin PIN (which unlocks it for the rest of the session).
Future<bool> ensureCategoryUnlocked(
    BuildContext context, WidgetRef ref, String category) async {
  final prefs = ref.read(appPreferencesProvider).value;
  final sessionUnlocked = ref.read(parentalSessionUnlockedProvider);
  if (prefs == null || !isCategoryLocked(category, prefs, sessionUnlocked)) {
    return true;
  }
  final l10n = AppLocalizations.of(context);
  final shown = context.displayName(category);
  if (!await promptAdminPin(context, ref, l10n.pinEnterAdminToUnlock(shown),
      action: l10n.pinUnlockAction(shown))) {
    return false;
  }
  ref.read(parentalSessionUnlockedProvider.notifier).state = {
    ...ref.read(parentalSessionUnlockedProvider),
    category,
  };
  return context.mounted;
}
