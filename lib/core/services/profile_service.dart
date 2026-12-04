// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:open_iptv/core/models/profile.dart';
import 'package:open_iptv/core/services/category_order.dart';
import 'package:open_iptv/core/storage/database.dart';
import 'package:open_iptv/core/storage/preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';

part 'profile_service.g.dart';

const _uuid = Uuid();
const _maxProfiles = 10;

@Riverpod(keepAlive: true)
ProfileService profileService(Ref ref) {
  final db = ref.watch(appDatabaseProvider);
  return ProfileService(
    db: db,
    prefsGetter: () => ref.read(appPreferencesProvider).value,
    // Favorites are cached on the active profile. Refreshing here (not in
    // each screen after its await) means it still happens when the screen
    // that toggled has already been closed.
    onFavoritesChanged: () => ref.invalidate(activeProfileProvider),
  );
}

@Riverpod(keepAlive: true)
Stream<List<Profile>> allProfiles(Ref ref) {
  final db = ref.watch(appDatabaseProvider);
  return db.watchAllProfiles();
}

@Riverpod(keepAlive: true)
Future<Profile?> activeProfile(Ref ref) async {
  final prefs = await ref.watch(appPreferencesProvider.future);
  final id = prefs.activeProfileId;
  if (id == null) return null;
  final db = ref.watch(appDatabaseProvider);
  return db.getProfileById(id);
}

class ProfileService {
  ProfileService({
    required this.db,
    this.prefsSnapshot,
    this.prefsGetter,
    this.onFavoritesChanged,
  });

  /// Called after a favorite is added or removed.
  final void Function()? onFavoritesChanged;

  final AppDatabase db;
  final AppPreferences? prefsSnapshot;
  final AppPreferences? Function()? prefsGetter;

  AppPreferences? get prefs => prefsSnapshot ?? prefsGetter?.call();

  Future<Profile> createProfile({
    required String name,
    String avatarEmoji = '🧑',
    String? pin,
    bool isAdmin = false,
    bool isKidsProfile = false,
    String? accentColor,
  }) async {
    final existing = await db.getAllProfiles();
    if (existing.length >= _maxProfiles) {
      throw StateError('Maximum of $_maxProfiles profiles reached.');
    }
    if (!isAdmin &&
        existing.any((p) => p.isAdmin) &&
        !existing.any((p) => p.isAdmin && p.hasPin)) {
      throw StateError(
          'Set a PIN on your admin profile before adding a restricted profile.');
    }

    final now = DateTime.now();
    final profile = Profile(
      id: _uuid.v4(),
      name: name,
      avatarEmoji: avatarEmoji,
      pinHash: pin != null ? _hashPin(pin) : null,
      isAdmin: isAdmin,
      isKidsProfile: isKidsProfile,
      createdAt: now,
      updatedAt: now,
      accentColor: accentColor ?? '0A84FF',
    );

    await db.upsertProfile(profile);

    // First profile created → make it active automatically.
    if (existing.isEmpty) {
      await prefs?.setActiveProfileId(profile.id);
    }

    return profile;
  }

  Future<void> updateProfile(Profile profile) async {
    await db.upsertProfile(profile.copyWith(updatedAt: DateTime.now()));
  }

  Future<void> deleteProfile(String id) async {
    final all = await db.getAllProfiles();
    final target = all.firstWhere((p) => p.id == id);
    final others = all.where((p) => p.id != id);
    if (target.isAdmin && others.isNotEmpty && !others.any((p) => p.isAdmin)) {
      throw StateError('Cannot delete the last admin account.');
    }
    await db.deleteProfile(id);
    if (prefs?.activeProfileId == id) {
      final remaining = await db.getAllProfiles();
      await prefs
          ?.setActiveProfileId(remaining.isNotEmpty ? remaining.first.id : '');
    }
  }

  /// [pinVerified]: the admin was already confirmed by fingerprint / face
  /// (admin profiles only — see AdminBiometric).
  Future<bool> switchToProfile(String id,
      {String? pin, bool pinVerified = false}) async {
    final profile = await db.getProfileById(id);
    if (profile == null) return false;

    if (profile.hasPin && !(pinVerified && profile.isAdmin)) {
      if (pin == null || _hashPin(pin) != profile.pinHash) return false;
    }

    await prefs?.setActiveProfileId(id);
    return true;
  }

  Future<void> setPin(String profileId, String pin) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    await db.upsertProfile(
      profile.copyWith(pinHash: _hashPin(pin), updatedAt: DateTime.now()),
    );
  }

  Future<void> clearPin(String profileId, {required String currentPin}) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    if (_hashPin(currentPin) != profile.pinHash) {
      throw ArgumentError('Incorrect PIN.');
    }
    if (profile.isAdmin) {
      final others =
          (await db.getAllProfiles()).where((p) => p.id != profileId);
      if (others.isNotEmpty) {
        throw StateError(
            'Cannot remove the admin PIN while other profiles exist.');
      }
    }
    await db.upsertProfile(
      profile.copyWith(clearPin: true, updatedAt: DateTime.now()),
    );
    // Fingerprint / face stands in for the admin PIN — with no PIN left,
    // it has nothing to stand in for (#47).
    if (profile.isAdmin) await prefs?.setAdminBiometricUnlock(false);
  }

  bool verifyPin(Profile profile, String pin) =>
      profile.pinHash != null && _hashPin(pin) == profile.pinHash;

  Future<bool> verifyAnyAdminPin(String pin) async {
    final all = await db.getAllProfiles();
    final hash = _hashPin(pin);
    return all.any((p) => p.isAdmin && p.pinHash == hash);
  }

  Future<void> toggleFavoriteChannel(String profileId, String channelId) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    final favs = List<String>.from(profile.favoriteChannelIds);
    if (favs.contains(channelId)) {
      favs.remove(channelId);
    } else {
      favs.add(channelId);
    }
    await db.upsertProfile(
      profile.copyWith(favoriteChannelIds: favs, updatedAt: DateTime.now()),
    );
    onFavoritesChanged?.call();
  }

  Future<void> toggleFavoriteMovie(String profileId, String movieId) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    final favs = List<String>.from(profile.favoriteMovieIds);
    if (favs.contains(movieId)) {
      favs.remove(movieId);
    } else {
      favs.add(movieId);
    }
    await db.upsertProfile(
      profile.copyWith(favoriteMovieIds: favs, updatedAt: DateTime.now()),
    );
    onFavoritesChanged?.call();
  }

  Future<void> toggleFavoriteSeries(String profileId, String seriesId) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    final favs = List<String>.from(profile.favoriteSeriesIds);
    if (favs.contains(seriesId)) {
      favs.remove(seriesId);
    } else {
      favs.add(seriesId);
    }
    await db.upsertProfile(
      profile.copyWith(favoriteSeriesIds: favs, updatedAt: DateTime.now()),
    );
    onFavoritesChanged?.call();
  }

  Future<void> hideCategory(String profileId, String category) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    final hidden = List<String>.from(profile.hiddenCategories);
    if (!hidden.contains(category)) {
      hidden.add(category);
      await db.upsertProfile(
        profile.copyWith(hiddenCategories: hidden, updatedAt: DateTime.now()),
      );
    }
  }

  Future<void> unhideCategory(String profileId, String category) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    final hidden = List<String>.from(profile.hiddenCategories)
      ..remove(category);
    await db.upsertProfile(
      profile.copyWith(hiddenCategories: hidden, updatedAt: DateTime.now()),
    );
  }

  /// Gives [category] a profile-specific name. A null, empty or unchanged
  /// name removes the custom one.
  Future<void> renameCategory(
      String profileId, String category, String? name) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    final names = Map<String, String>.from(profile.categoryNames);
    final clean = name?.trim() ?? '';
    if (clean.isEmpty || clean == category) {
      names.remove(category);
    } else {
      names[category] = clean;
    }
    await db.upsertProfile(
      profile.copyWith(categoryNames: names, updatedAt: DateTime.now()),
    );
  }

  /// Moves [category] one place up (-1) or down (+1) within [visible], the
  /// list the user sees, and saves that as the profile's category order.
  Future<void> moveCategory(String profileId, List<String> visible,
      String category, int delta) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    await db.upsertProfile(
      profile.copyWith(
        categoryOrder: reorderedCategories(
            visible, category, delta, profile.categoryOrder),
        updatedAt: DateTime.now(),
      ),
    );
  }

  /// Saves [arranged], the categories top to bottom as the user sees them,
  /// as the profile's category order. Categories not in the list (hidden,
  /// locked) keep their saved place after it.
  Future<void> arrangeCategories(
      String profileId, List<String> arranged) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    await db.upsertProfile(
      profile.copyWith(
        categoryOrder: [
          ...arranged,
          ...profile.categoryOrder.where((c) => !arranged.contains(c)),
        ],
        updatedAt: DateTime.now(),
      ),
    );
  }

  /// Back to the provider's category names and order.
  Future<void> resetCategoryCustomisation(String profileId) async {
    final profile = await db.getProfileById(profileId);
    if (profile == null) return;
    await db.upsertProfile(
      profile.copyWith(
          categoryNames: const {},
          categoryOrder: const [],
          updatedAt: DateTime.now()),
    );
  }

  static String _hashPin(String pin) {
    return sha256.convert(utf8.encode(pin)).toString();
  }
}

// Provider for the AppDatabase — kept here to avoid circular imports.
@Riverpod(keepAlive: true)
AppDatabase appDatabase(Ref ref) {
  return AppDatabase();
}

/// Just the active profile's id. Watch this instead of [activeProfileProvider]
/// when only the id matters, so favorite toggles (which invalidate
/// activeProfileProvider) don't rebuild or re-subscribe dependents.
final activeProfileIdProvider = Provider<String?>(
    (ref) => ref.watch(activeProfileProvider.select((a) => a.value?.id)));
