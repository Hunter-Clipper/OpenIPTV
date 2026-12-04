// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'package:cupertino_ui/cupertino_ui.dart'
    show
        CupertinoLocalizations,
        DefaultCupertinoLocalizations,
        GlobalCupertinoLocalizations;
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart'
    show
        DefaultMaterialLocalizations,
        GlobalMaterialLocalizations,
        MaterialLocalizations;
import 'package:open_iptv/l10n/gen/app_localizations.dart';

/// Localization delegates for every MaterialApp.
///
/// Not `AppLocalizations.localizationsDelegates`: the generated list uses the
/// SDK's old Material/Cupertino delegates, which fill a different
/// `MaterialLocalizations` type than the one `material_ui` widgets read. With
/// a non-English language the widgets found nothing, and the bottom navigation
/// bar crashed (the top crash in the anonymous reports, 0.15.1 onward).
///
/// The three fallbacks at the end are a safety net: Flutter asks the delegates
/// in order and uses the first that supports the language, so they only act
/// when the real ones have nothing for it. Then the framework's own labels
/// (tab semantics, dialog buttons, date and time formats) show in English
/// instead of a missing lookup crashing a screen or leaving a grey box where
/// the bottom bar should be.
const appLocalizationsDelegates = <LocalizationsDelegate<dynamic>>[
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  _FallbackDelegate<MaterialLocalizations>(DefaultMaterialLocalizations()),
  _FallbackDelegate<CupertinoLocalizations>(DefaultCupertinoLocalizations()),
  _FallbackDelegate<WidgetsLocalizations>(DefaultWidgetsLocalizations()),
];

/// Supplies [_value] for any language, so a lookup of type [T] never comes
/// back empty. Listed after the real delegates, which win for every language
/// they support.
class _FallbackDelegate<T> extends LocalizationsDelegate<T> {
  const _FallbackDelegate(this._value);

  final T _value;

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<T> load(Locale locale) => SynchronousFuture<T>(_value);

  @override
  bool shouldReload(covariant LocalizationsDelegate<T> old) => false;
}

/// Pref value meaning "follow the system language".
const kLanguageAuto = 'auto';

/// How each shipped language is written in its own language, so people can
/// find theirs whatever the app currently shows. Add a line here when a new
/// `app_<tag>.arb` is added (see docs/design/translations.md).
const _nativeNames = <String, String>{
  'en': 'English',
  'es': 'Español',
};

/// Languages offered in the picker (every locale the app ships), English
/// first and the rest alphabetical by native name.
List<Locale> get shippedLanguages {
  final all = [...AppLocalizations.supportedLocales];
  all.sort((a, b) {
    if (a.languageCode == 'en') return -1;
    if (b.languageCode == 'en') return 1;
    return languageName(a).compareTo(languageName(b));
  });
  return all;
}

/// "Español", or the bare tag when a language has no entry yet.
String languageName(Locale l) => _nativeNames[l.toLanguageTag()] ??
    _nativeNames[l.languageCode] ??
    l.toLanguageTag();

/// The locale to force on the app for a stored [pref], or null for 'auto' —
/// with no forced locale Flutter picks the best shipped match for the
/// system's language list and follows later system changes by itself.
/// A tag we don't ship resolves to English.
Locale? localeForPref(String pref) {
  if (pref == kLanguageAuto) return null;
  final parts = pref.split('-');
  final wanted = Locale(parts.first, parts.length > 1 ? parts[1] : null);
  final supported = AppLocalizations.supportedLocales;
  for (final l in supported) {
    if (l == wanted) return l;
  }
  for (final l in supported) {
    if (l.languageCode == wanted.languageCode) return l;
  }
  return const Locale('en');
}
