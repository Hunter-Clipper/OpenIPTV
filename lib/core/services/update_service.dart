// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// Where release info comes from: the GitHub releases API for this repo.
/// Overridable at build time (`--dart-define=OPENIPTV_UPDATE_FEED=…`) so the
/// update flow can be exercised against a local test feed.
const _updateFeedUrl = String.fromEnvironment(
  'OPENIPTV_UPDATE_FEED',
  defaultValue:
      'https://api.github.com/repos/Hunter-Clipper/OpenIPTV/releases/latest',
);

/// The release file this build installs from. Every client (Android, and
/// later Windows, web…) looks only for its own file in a release, so a
/// release made for another platform is never offered here. Android's name
/// is fixed: installs already in the field and the TV Downloader code look
/// for exactly `app-release.apk`.
const androidReleaseAsset = 'app-release.apk';

/// "OpenIPTV Video", the add-on that shows the picture on the Android Auto
/// screen (android/carvideo). Attached to each release under this name.
const carVideoAddonAsset = 'OpenIPTV-car-video.apk';
const carVideoAddonPackage = 'com.openiptv.app.carvideo';

/// The add-on version (versionCode) this app works with; older installs
/// are offered an update.
const carVideoAddonVersion = 1;

/// The official app's package name. Only this build is offered the official
/// project's releases; a fork that changes its package name is never sent our
/// release notes or our APK, and one that points the feed at its own
/// releases gets its own (see `OPENIPTV_UPDATE_FEED`).
const _officialPackage = 'com.openiptv.app';

/// Whether the build was given its own update feed (forks, test feeds).
const _customFeed = bool.hasEnvironment('OPENIPTV_UPDATE_FEED');

/// Mirror downloads (Cloudflare R2). Official builds only: a build with its
/// own feed downloads from that feed's release and nowhere else, unless it
/// also sets `OPENIPTV_UPDATE_MIRROR` (a base URL holding `latest/<asset>`).
const _r2MirrorBaseUrl = String.fromEnvironment(
  'OPENIPTV_UPDATE_MIRROR',
  defaultValue:
      _customFeed ? '' : 'https://openiptv-mirror.hunterclipper.com',
);
const _r2MirrorFallbackUrl = _customFeed
    ? ''
    : 'https://pub-0edfbe67bad843dea3904e2a16a01d62.r2.dev';
const _playStoreInstaller = 'com.android.vending';

/// A semantic version (major.minor.patch); anything after the numbers
/// (`+build`, `-beta`) is ignored for comparison.
@immutable
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  static final _pattern = RegExp(r'^\s*v?(\d+)(?:\.(\d+))?(?:\.(\d+))?');

  /// Parses "0.10.45", "v0.10.45", "0.10.45+1". Returns null if unparseable.
  static AppVersion? tryParse(String? text) {
    final m = _pattern.firstMatch(text ?? '');
    if (m == null) return null;
    int part(int i) => int.tryParse(m.group(i) ?? '0') ?? 0;
    return AppVersion(part(1), part(2), part(3));
  }

  @override
  int compareTo(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  bool operator >(AppVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

/// The latest published release.
@immutable
class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.title,
    required this.notes,
    required this.apkUrl,
    this.apkSize,
  });

  /// Builds from a GitHub `releases/latest` response. Returns null if it has
  /// no usable version tag, or doesn't include this client's file
  /// ([assetName]) — e.g. a release made only for another platform.
  static UpdateInfo? fromGitHubJson(
    Map<String, dynamic> json, {
    String assetName = androidReleaseAsset,
  }) {
    final version = AppVersion.tryParse(json['tag_name'] as String?);
    if (version == null) return null;
    String? apkUrl;
    int? apkSize;
    for (final a in (json['assets'] as List<dynamic>? ?? const [])) {
      final asset = a as Map<String, dynamic>;
      if (asset['name'] == assetName) {
        apkUrl = asset['browser_download_url'] as String?;
        apkSize = (asset['size'] as num?)?.toInt();
        break;
      }
    }
    if (apkUrl == null) return null;
    return UpdateInfo(
      version: version,
      title: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : 'v$version',
      notes: (json['body'] as String? ?? '').trim(),
      apkUrl: apkUrl,
      apkSize: apkSize,
    );
  }

  final AppVersion version;
  final String title;
  // The release's changelog (GitHub-flavoured Markdown).
  final String notes;
  final String apkUrl;
  final int? apkSize;
}

/// Finds, downloads and installs app updates for sideloaded installs (Fire
/// TV via Downloader, other Android devices without Google Play). Play Store
/// installs are left to the store.
class UpdateService {
  UpdateService({http.Client? client})
      : _client = client ?? http.Client(),
        _ownsClient = client == null;

  static const _channel = MethodChannel('openiptv/updates');

  final http.Client _client;
  final bool _ownsClient;

  /// Closes the internally-created [http.Client] if this instance owns it.
  /// Called by [updateServiceProvider]'s `ref.onDispose`.
  Future<void> dispose() async {
    if (_ownsClient) _client.close();
  }

  Future<AppVersion?> installedVersion() async =>
      AppVersion.tryParse((await PackageInfo.fromPlatform()).version);

  /// Whether this install should self-update at all (false for Play Store
  /// installs, and on non-Android platforms). Asked once: the installer
  /// can't change while the app runs.
  Future<bool> isSelfUpdatable() => _selfUpdatable;
  late final Future<bool> _selfUpdatable = _askSelfUpdatable();

  Future<bool> _askSelfUpdatable() async {
    if (!Platform.isAndroid) return false;
    try {
      if (!_customFeed &&
          (await PackageInfo.fromPlatform()).packageName != _officialPackage) {
        return false; // a renamed fork must not follow our releases
      }
    } catch (_) {
      // Unknown package: fall through to the installer check.
    }
    try {
      final installer = await _channel.invokeMethod<String>('installerPackage');
      return installer != _playStoreInstaller;
    } on PlatformException {
      return true;
    }
  }

  /// The latest release, or null if the check failed (or it doesn't include
  /// [assetName]). Anonymous request — no device or user identifiers are sent.
  Future<UpdateInfo?> fetchLatest(
      {String assetName = androidReleaseAsset}) async {
    try {
      final response = await _client.get(
        Uri.parse(_updateFeedUrl),
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'OpenIPTV-updater',
        },
      ).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      return UpdateInfo.fromGitHubJson(
          jsonDecode(response.body) as Map<String, dynamic>,
          assetName: assetName);
    } catch (e) {
      debugPrint('[OTV-update] check failed: $e');
      return null;
    }
  }

  /// The latest release if it's newer than what's installed, else null.
  Future<UpdateInfo?> checkForUpdate() async {
    final (latest, installed) = await (fetchLatest(), installedVersion()).wait;
    if (latest == null || installed == null) return null;
    return latest.version > installed ? latest : null;
  }

  Future<bool> canInstallPackages() async {
    try {
      return await _channel.invokeMethod<bool>('canInstallPackages') ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// The installed version (versionCode) of another app, or null if it
  /// isn't installed.
  Future<int?> packageVersion(String package) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel
          .invokeMethod<int>('packageVersion', {'package': package});
    } on PlatformException {
      return null;
    }
  }

  Future<void> openInstallPermissionSettings() =>
      _channel.invokeMethod('openInstallPermissionSettings');

  /// Downloads the update APK into the app cache (the directory the native
  /// FileProvider exposes), reporting progress as 0..1 when the size is known.
  Future<File> download(UpdateInfo info,
      {void Function(double? progress)? onProgress,
      String fileName = 'OpenIPTV'}) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/updates');
    if (dir.existsSync()) dir.deleteSync(recursive: true); // stale downloads
    dir.createSync(recursive: true);
    final file = File('${dir.path}/$fileName-${info.version}.apk');

    // Default to GitHub; fall back to the Cloudflare R2 mirror.
    final mirrorAsset =
        fileName == 'OpenIPTV' ? androidReleaseAsset : carVideoAddonAsset;
    final urls = <String>[
      info.apkUrl,
      if (_r2MirrorBaseUrl.isNotEmpty)
        '$_r2MirrorBaseUrl/latest/$mirrorAsset',
      if (_r2MirrorFallbackUrl.isNotEmpty)
        '$_r2MirrorFallbackUrl/latest/$mirrorAsset',
    ];

    http.StreamedResponse? response;
    for (final url in urls) {
      try {
        final r = await _client
            .send(http.Request('GET', Uri.parse(url)))
            .timeout(const Duration(seconds: 30));
        // A mirror copy must be the same size as the release asset, or it
        // is a stale older build (installing it would fail as a downgrade).
        final sizeKnown = info.apkSize != null && fileName == 'OpenIPTV';
        final stale = url != info.apkUrl &&
            sizeKnown &&
            r.contentLength != info.apkSize;
        if (r.statusCode == 200 && !stale) {
          response = r;
          break;
        }
      } catch (_) {
        // try next
      }
    }
    if (response == null) {
      throw const HttpException('http_download_failed');
    }
    if (response.statusCode != 200) {
      throw HttpException('http_${response.statusCode}');
    }
    final total = response.contentLength ?? info.apkSize;
    var received = 0;
    final sink = file.openWrite();
    try {
      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(total == null || total == 0 ? null : received / total);
      }
    } finally {
      await sink.close();
    }
    if (total != null && received != total) {
      throw const HttpException('incomplete_download');
    }
    return file;
  }

  /// Hands the downloaded APK to Android's package installer, which shows its
  /// own confirmation screen.
  Future<void> install(File apk) =>
      _channel.invokeMethod('installApk', {'path': apk.path});
}

final updateServiceProvider = Provider<UpdateService>((ref) {
  final service = UpdateService();
  ref.onDispose(service.dispose);
  return service;
});
