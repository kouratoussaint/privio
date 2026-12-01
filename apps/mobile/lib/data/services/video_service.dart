import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/errors/app_failure.dart';
import 'photo_picker.dart' show PhotoSource;

/// Lot 7.5 (ADR-058) — vidéos : choix, préparation et lecture sur le téléphone.
///
/// La vidéo choisie est RECOMPRESSÉE sur le téléphone (480 px sur le petit côté, H.264 et
/// AAC, environ 1 Mbit/s : 5 à 8 Mo par minute), coupée à la durée maximale, puis envoyée ;
/// le serveur la revérifie et en retire toutes les métadonnées (position, dates). Les
/// fichiers de travail restent dans le dossier privé de Privio et sont effacés aussitôt
/// lus : la vidéo n'est ensuite gardée que chiffrée. Rien n'est enregistré dans la galerie.

/// Vidéo prête à l'envoi.
class PreparedVideo {
  const PreparedVideo({
    required this.bytes,
    required this.thumbnail,
    required this.durationMs,
    required this.width,
    required this.height,
    this.trimmed = false,
    this.startMs = 0,
  });

  final Uint8List bytes;

  /// Première image (JPEG, 480 px au plus).
  final Uint8List thumbnail;
  final int durationMs;
  final int width;
  final int height;

  /// La vidéo d'origine était plus longue que la durée permise : seul un passage part.
  final bool trimmed;

  /// Lot 7.9 : début du passage choisi dans la vidéo d'origine (ms).
  final int startMs;
}

abstract interface class VideoService {
  /// Chemin de la vidéo choisie (fichier privé à Privio), ou null si la personne renonce.
  /// Appareil photo : l'enregistrement s'arrête de lui-même à [maxSeconds].
  Future<String?> pick(PhotoSource source, {required int maxSeconds});

  /// Lot 7.9 : durée de la vidéo choisie (ms), ou null si elle est illisible.
  Future<int?> durationMs(String path);

  /// Lot 7.9 : efface la vidéo choisie quand la personne renonce avant la préparation.
  Future<void> discard(String path);

  /// Recompresse la vidéo (voir plus haut) ; [onProgress] de 0 à 1. Le fichier choisi est
  /// effacé ensuite. Erreurs : [FailureCode.videoUnreadable], [FailureCode.mediaTooLarge].
  /// Lot 7.9 : seul le passage qui commence à [startMs] (durée [maxSeconds]) est gardé.
  Future<PreparedVideo> prepare(
    String path, {
    required int maxSeconds,
    required int maxBytes,
    int startMs = 0,
    void Function(double progress)? onProgress,
  });

  /// Abandonne la préparation en cours.
  Future<void> cancel();

  /// Copie déchiffrée le temps de la lecture (dossier privé), à rendre par [release].
  Future<File> playable(String key, Uint8List bytes);
  Future<void> release(File file);
}

/// Implémentation Android : sélecteur du système (aucune autorisation de lire toute la
/// galerie) et canal natif « privio/video » (Media3 Transformer).
class DeviceVideoService implements VideoService {
  DeviceVideoService() : _picker = ImagePicker();

  final ImagePicker _picker;
  static const _channel = MethodChannel('privio/video');
  bool _swept = false;

  /// Paliers essayés tant que la vidéo dépasse la taille permise.
  static const _steps = [(480, 1000000), (360, 600000), (360, 350000)];

  Future<Directory> _dir(String name) async {
    final base = await getTemporaryDirectory();
    if (!_swept) {
      // Restes d'une session interrompue (application fermée pendant une lecture).
      _swept = true;
      for (final old in ['privio_video', 'privio_play']) {
        final d = Directory('${base.path}/$old');
        if (await d.exists()) await d.delete(recursive: true).catchError((Object _) => d);
      }
    }
    return Directory('${base.path}/$name').create(recursive: true);
  }

  @override
  Future<String?> pick(PhotoSource source, {required int maxSeconds}) async {
    try {
      final file = await _picker.pickVideo(
        source: source == PhotoSource.camera ? ImageSource.camera : ImageSource.gallery,
        maxDuration: Duration(seconds: maxSeconds),
      );
      return file?.path;
    } on PlatformException {
      throw const AppFailure(FailureCode.cameraUnavailable);
    }
  }

  @override
  Future<int?> durationMs(String path) async {
    try {
      final info = await _probe(path);
      if (info['hasVideo'] != true) return null;
      return (info['durationMs'] as num?)?.toInt();
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> discard(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete().catchError((Object _) => f);
  }

  @override
  Future<PreparedVideo> prepare(
    String path, {
    required int maxSeconds,
    required int maxBytes,
    int startMs = 0,
    void Function(double progress)? onProgress,
  }) async {
    final work = await _dir('privio_video');
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final out = File('${work.path}/$stamp.mp4');
    final thumb = File('${work.path}/$stamp.jpg');
    try {
      final source = await _probe(path);
      if (source['hasVideo'] != true) throw const AppFailure(FailureCode.videoUnreadable);
      final maxMs = maxSeconds * 1000;
      Uint8List? bytes;
      for (final (i, (short, bitrate)) in _steps.indexed) {
        await _transcode(path, out.path, maxMs, startMs, short, bitrate, (p) {
          // Chaque nouvel essai reprend la barre là où elle en est (plus lent, plus petit).
          onProgress?.call(((i + p) / (i + 1)).clamp(0.0, 0.99));
        });
        bytes = await out.readAsBytes();
        if (bytes.length <= maxBytes) break;
      }
      if (bytes == null || bytes.length > maxBytes) {
        throw const AppFailure(FailureCode.mediaTooLarge);
      }
      await _channel.invokeMethod<Object?>('thumbnail', {
        'path': out.path,
        'output': thumb.path,
        'maxSide': 480,
      });
      final result = await _probe(out.path);
      onProgress?.call(1);
      return PreparedVideo(
        bytes: bytes,
        thumbnail: await thumb.readAsBytes(),
        durationMs: (result['durationMs'] as num?)?.toInt() ?? maxMs,
        width: (result['width'] as num?)?.toInt() ?? 0,
        height: (result['height'] as num?)?.toInt() ?? 0,
        trimmed: ((source['durationMs'] as num?)?.toInt() ?? 0) > maxMs + 500,
        startMs: startMs,
      );
    } on PlatformException {
      throw const AppFailure(FailureCode.videoUnreadable);
    } finally {
      for (final f in [out, thumb, File(path)]) {
        if (await f.exists()) await f.delete().catchError((Object _) => f);
      }
    }
  }

  Future<Map<Object?, Object?>> _probe(String path) async =>
      await _channel.invokeMethod<Map<Object?, Object?>>('probe', {'path': path}) ?? const {};

  Future<void> _transcode(
    String path,
    String output,
    int maxMs,
    int startMs,
    int shortSide,
    int bitrate,
    void Function(double) onProgress,
  ) async {
    final done = _channel.invokeMethod<Object?>('transcode', {
      'path': path,
      'output': output,
      'maxMs': maxMs,
      'startMs': startMs,
      'shortSide': shortSide,
      'videoBitrate': bitrate,
    });
    final timer = Timer.periodic(const Duration(milliseconds: 400), (_) async {
      try {
        final p = await _channel.invokeMethod<int>('progress');
        if (p != null) onProgress(p / 100);
      } on PlatformException {
        // Avancement indisponible : la barre attend la fin.
      }
    });
    try {
      await done;
    } finally {
      timer.cancel();
    }
  }

  @override
  Future<void> cancel() => _channel.invokeMethod<Object?>('cancel');

  @override
  Future<File> playable(String key, Uint8List bytes) async {
    final dir = await _dir('privio_play');
    final safe = key.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final file = File('${dir.path}/$safe.mp4');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  @override
  Future<void> release(File file) async {
    if (await file.exists()) await file.delete().catchError((Object _) => file);
  }
}
