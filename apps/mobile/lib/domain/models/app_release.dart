/// Lot 6.4 (ADR-060) — canal de mise à jour : le fichier version.json publié par la CI à
/// côté des APK (Releases GitHub du dépôt public), lu par l'application à chaque ouverture.
library;

/// Note d'une livraison : titre et rubriques « Ajouts », « Améliorations », « Corrections ».
class ReleaseNote {
  const ReleaseNote({
    required this.title,
    this.added = const [],
    this.improved = const [],
    this.fixed = const [],
  });

  factory ReleaseNote.fromJson(Map<String, dynamic> j) => ReleaseNote(
    title: (j['title'] as String?) ?? '',
    added: _lines(j['ajouts']),
    improved: _lines(j['ameliorations']),
    fixed: _lines(j['corrections']),
  );

  final String title;
  final List<String> added;
  final List<String> improved;
  final List<String> fixed;
}

List<String> _lines(Object? v) => [for (final x in (v as List<dynamic>? ?? const [])) '$x'];

/// Fichier d'installation pour un processeur.
class ReleaseApk {
  const ReleaseApk({required this.url, required this.sha256, required this.bytes});

  factory ReleaseApk.fromJson(Map<String, dynamic> j) => ReleaseApk(
    url: j['url'] as String,
    sha256: (j['sha256'] as String).toLowerCase(),
    bytes: (j['bytes'] as num).toInt(),
  );

  final String url;
  final String sha256;
  final int bytes;
}

/// Une version publiée.
class AppRelease {
  const AppRelease({
    required this.name,
    required this.build,
    required this.notes,
    this.publishedAt,
    this.apks = const {},
  });

  factory AppRelease.fromJson(Map<String, dynamic> j) => AppRelease(
    name: j['name'] as String,
    build: (j['build'] as num).toInt(),
    publishedAt: DateTime.tryParse('${j['published_at']}'),
    notes: [
      for (final n in (j['notes'] as List<dynamic>? ?? const []))
        ReleaseNote.fromJson(Map<String, dynamic>.from(n as Map)),
    ],
    apks: {
      for (final e in (Map<String, dynamic>.from(j['apk'] as Map? ?? const {})).entries)
        e.key: ReleaseApk.fromJson(Map<String, dynamic>.from(e.value as Map)),
    },
  );

  /// « 0.1.0+105 ».
  final String name;
  final int build;
  final DateTime? publishedAt;
  final List<ReleaseNote> notes;

  /// Par processeur : « arm64 », « 32bits ».
  final Map<String, ReleaseApk> apks;
}

/// Contenu du canal : dernière version, version minimale, historique des notes.
class UpdateManifest {
  const UpdateManifest({required this.latest, this.minBuild = 0, this.history = const []});

  factory UpdateManifest.fromJson(Map<String, dynamic> j) => UpdateManifest(
    latest: AppRelease.fromJson(Map<String, dynamic>.from(j['latest'] as Map)),
    minBuild: (j['min_build'] as num?)?.toInt() ?? 0,
    history: [
      for (final h in (j['history'] as List<dynamic>? ?? const []))
        AppRelease.fromJson(Map<String, dynamic>.from(h as Map)),
    ],
  );

  final AppRelease latest;

  /// Versions plus anciennes : seule la mise à jour reste possible (0 : aucune).
  final int minBuild;

  /// Versions publiées, la plus récente d'abord (notes des versions précédentes).
  final List<AppRelease> history;

  /// Versions publiées après [build] (nouveautés depuis la version installée).
  List<AppRelease> since(int build) => [
    for (final r in history)
      if (r.build > build) r,
  ];
}
