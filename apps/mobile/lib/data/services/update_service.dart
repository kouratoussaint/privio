import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/errors/app_failure.dart';
import '../../domain/models/app_release.dart';

/// Lot 6.4 (ADR-060) — mises à jour dans l'application.
///
/// Le canal (version.json) et les APK sont publiés par la CI dans les « Releases » du dépôt
/// public (téléchargement servi par le CDN de GitHub, sans compte). L'APK est téléchargé dans
/// le dossier privé de Privio (reprise après une coupure), son empreinte SHA-256 est
/// comparée à celle du canal, puis il est remis à l'installateur d'Android, qui affiche sa
/// confirmation et vérifie lui-même que la signature est celle de la version installée.
abstract interface class UpdateService {
  /// Canal de mise à jour, ou null (pas de canal, réseau absent, fichier illisible).
  Future<UpdateManifest?> fetchManifest();

  /// APK adapté au processeur (« arm64 », « 32bits »), ou null.
  Future<String?> abi();

  /// Télécharge et vérifie l'APK ; renvoie son chemin. [onProgress] : octets reçus / total.
  /// [cancelled] : interrompt (le morceau reçu est gardé pour reprendre plus tard).
  /// Erreurs : [FailureCode.network], [FailureCode.updateCorrupted].
  Future<String> download(
    ReleaseApk apk,
    String fileName, {
    void Function(int received, int total)? onProgress,
    bool Function()? cancelled,
  });

  /// Privio a-t-il l'accord « Installer des applis inconnues » ?
  Future<bool> canInstall();
  Future<void> openInstallSettings();

  /// Ouvre l'installateur d'Android.
  Future<void> install(String path);

  /// Lot 7.8 : efface les APK téléchargés d'une version déjà installée (ou plus ancienne),
  /// une fois Privio relancé dans sa nouvelle version.
  Future<void> cleanup(int installedBuild);
}

/// Numéro de version d'un fichier téléchargé (« privio-105-arm64.apk » → 105).
int? downloadedBuildOf(String fileName) {
  final m = RegExp(r'^privio-(\d+)-[a-z0-9]+\.apk(\.part)?$').firstMatch(fileName);
  return m == null ? null : int.parse(m[1]!);
}

/// Sans canal (développement, tests, configuration absente) : jamais de mise à jour.
class NoUpdateService implements UpdateService {
  const NoUpdateService();

  @override
  Future<UpdateManifest?> fetchManifest() async => null;
  @override
  Future<String?> abi() async => null;
  @override
  Future<String> download(
    ReleaseApk apk,
    String fileName, {
    void Function(int received, int total)? onProgress,
    bool Function()? cancelled,
  }) => throw const AppFailure(FailureCode.network);
  @override
  Future<bool> canInstall() async => false;
  @override
  Future<void> openInstallSettings() async {}
  @override
  Future<void> install(String path) async {}
  @override
  Future<void> cleanup(int installedBuild) async {}
}

/// Téléchargement interrompu par la personne.
class UpdateCancelled implements Exception {
  const UpdateCancelled();
}

class DeviceUpdateService implements UpdateService {
  DeviceUpdateService(this.manifestUrl);

  final String manifestUrl;
  static const _channel = MethodChannel('privio/update');

  HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 20);

  @override
  Future<UpdateManifest?> fetchManifest() async {
    final uri = Uri.tryParse(manifestUrl);
    if (uri == null || uri.scheme != 'https') return null;
    final client = _client();
    try {
      final req = await client.getUrl(uri);
      // Toujours la dernière version du fichier, jamais une copie gardée en route.
      req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
      return UpdateManifest.fromJson(Map<String, dynamic>.from(jsonDecode(text) as Map));
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<String?> abi() async {
    try {
      return await _channel.invokeMethod<String>('abi');
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String> download(
    ReleaseApk apk,
    String fileName, {
    void Function(int received, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final base = await getTemporaryDirectory();
    final dir = await Directory('${base.path}/privio_update').create(recursive: true);
    // Une seule version gardée : les fichiers d'une version plus ancienne sont effacés.
    await for (final f in dir.list()) {
      if (f is File && !f.path.endsWith('/$fileName') && !f.path.endsWith('/$fileName.part')) {
        await f.delete().catchError((Object _) => f);
      }
    }
    final done = File('${dir.path}/$fileName');
    if (await done.exists() && await _sha256(done) == apk.sha256) return done.path;
    final part = File('${dir.path}/$fileName.part');
    var have = await part.exists() ? await part.length() : 0;
    if (have >= apk.bytes) {
      await part.delete();
      have = 0;
    }
    final client = _client();
    try {
      var uri = Uri.parse(apk.url);
      HttpClientResponse res;
      // Redirections suivies à la main : l'en-tête de reprise (Range) doit les suivre.
      for (var hop = 0; ; hop++) {
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
        res = await req.close().timeout(const Duration(seconds: 30));
        final location = res.headers.value(HttpHeaders.locationHeader);
        if (res.isRedirect && location != null && hop < 5) {
          await res.drain<void>();
          uri = uri.resolve(location);
          continue;
        }
        break;
      }
      final IOSink sink;
      if (res.statusCode == 206 && have > 0) {
        sink = part.openWrite(mode: FileMode.append);
      } else if (res.statusCode == 200) {
        have = 0; // reprise refusée : on recommence
        sink = part.openWrite();
      } else {
        await res.drain<void>();
        throw const AppFailure(FailureCode.network);
      }
      try {
        onProgress?.call(have, apk.bytes);
        await for (final chunk in res.timeout(const Duration(seconds: 30))) {
          if (cancelled?.call() ?? false) throw const UpdateCancelled();
          sink.add(chunk);
          have += chunk.length;
          if (have > apk.bytes) throw const AppFailure(FailureCode.updateCorrupted);
          onProgress?.call(have, apk.bytes);
        }
      } finally {
        await sink.close();
      }
    } on AppFailure catch (e) {
      if (e.code == FailureCode.updateCorrupted) await part.delete().catchError((Object _) => part);
      rethrow;
    } on UpdateCancelled {
      rethrow;
    } on Object {
      throw const AppFailure(FailureCode.network);
    } finally {
      client.close(force: true);
    }
    if (have < apk.bytes) throw const AppFailure(FailureCode.network);
    if (await _sha256(part) != apk.sha256) {
      await part.delete();
      throw const AppFailure(FailureCode.updateCorrupted);
    }
    await part.rename(done.path);
    return done.path;
  }

  static Future<String> _sha256(File file) async {
    final sink = Sha256().newHashSink();
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
    sink.close();
    final hash = await sink.hash();
    return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  @override
  Future<bool> canInstall() async {
    try {
      return await _channel.invokeMethod<bool>('canInstall') ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> openInstallSettings() async {
    try {
      await _channel.invokeMethod<Object?>('openInstallSettings');
    } on PlatformException {
      // Réglage introuvable : la personne le cherchera elle-même (texte d'aide affiché).
    }
  }

  @override
  Future<void> cleanup(int installedBuild) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/privio_update');
    if (!await dir.exists()) return;
    await for (final f in dir.list()) {
      final build = downloadedBuildOf(f.uri.pathSegments.last);
      if (f is File && build != null && build <= installedBuild) {
        await f.delete().catchError((Object _) => f);
      }
    }
  }

  @override
  Future<void> install(String path) async {
    try {
      await _channel.invokeMethod<Object?>('install', {'path': path});
    } on PlatformException {
      throw const AppFailure(FailureCode.updateInstallFailed);
    }
  }
}
