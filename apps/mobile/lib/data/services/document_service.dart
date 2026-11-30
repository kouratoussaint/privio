import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/errors/app_failure.dart';

/// Lot 7.6 (ADR-059) — documents PDF : choix et lecture sur le téléphone.
///
/// Le document est choisi par le sélecteur du système (aucune autorisation de lire les
/// fichiers du téléphone), copié dans le dossier privé de Privio, lu puis effacé : il n'est
/// ensuite gardé que chiffré. Il n'est jamais ouvert par une autre application : les pages
/// sont dessinées en images par le lecteur PDF intégré à Android (ni script, ni lien, ni
/// formulaire exécuté). Aucun enregistrement, partage ni impression.

/// Document choisi (fichier de travail privé).
class PickedDocument {
  const PickedDocument({required this.path, required this.name, required this.bytes});

  final String path;
  final String name;
  final int bytes;
}

abstract interface class DocumentService {
  /// Document choisi, ou null si la personne renonce. Plus lourd que [maxBytes] :
  /// [FailureCode.mediaTooLarge].
  Future<PickedDocument?> pick({required int maxBytes});

  /// Nombre de pages ; document protégé : [FailureCode.documentProtected], illisible :
  /// [FailureCode.documentUnreadable].
  Future<int> pageCount(String path);

  /// Page [page] (à partir de 0) en image, à la largeur [width] (pixels).
  Future<Uint8List> renderPage(String path, int page, int width);

  /// Libère le lecteur du document.
  Future<void> close(String path);

  /// Octets du fichier de travail, puis effacement.
  Future<Uint8List> take(String path);

  /// Copie déchiffrée le temps de la lecture (dossier privé), à rendre par [release].
  Future<String> readable(String key, Uint8List bytes);
  Future<void> release(String path);
}

AppFailure _failure(PlatformException e) => AppFailure(switch (e.code) {
  'DOCUMENT_PROTECTED' => FailureCode.documentProtected,
  'DOCUMENT_PICKER_UNAVAILABLE' => FailureCode.cameraUnavailable,
  _ => FailureCode.documentUnreadable,
});

/// Implémentation Android : canal natif « privio/document ».
class DeviceDocumentService implements DocumentService {
  static const _channel = MethodChannel('privio/document');
  bool _swept = false;

  Future<Directory> _dir() async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/privio_read');
    if (!_swept) {
      // Restes d'une session interrompue (application fermée pendant une lecture).
      _swept = true;
      if (await dir.exists()) await dir.delete(recursive: true).catchError((Object _) => dir);
    }
    return dir.create(recursive: true);
  }

  @override
  Future<PickedDocument?> pick({required int maxBytes}) async {
    try {
      final r = await _channel.invokeMethod<Map<Object?, Object?>>('pick', {'maxBytes': maxBytes});
      if (r == null) return null;
      if (r['tooLarge'] == true) throw const AppFailure(FailureCode.mediaTooLarge);
      return PickedDocument(
        path: r['path']! as String,
        name: (r['name'] as String?) ?? 'Document.pdf',
        bytes: (r['bytes'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException catch (e) {
      throw _failure(e);
    }
  }

  @override
  Future<int> pageCount(String path) async {
    try {
      return await _channel.invokeMethod<int>('pages', {'path': path}) ?? 0;
    } on PlatformException catch (e) {
      throw _failure(e);
    }
  }

  @override
  Future<Uint8List> renderPage(String path, int page, int width) async {
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('render', {
        'path': path,
        'page': page,
        'width': width,
      });
      if (bytes == null) throw const AppFailure(FailureCode.documentUnreadable);
      return bytes;
    } on PlatformException catch (e) {
      throw _failure(e);
    }
  }

  @override
  Future<void> close(String path) async {
    try {
      await _channel.invokeMethod<Object?>('close', {'path': path});
    } on PlatformException {
      // Déjà fermé.
    }
  }

  @override
  Future<Uint8List> take(String path) async {
    final file = File(path);
    try {
      return await file.readAsBytes();
    } finally {
      if (await file.exists()) await file.delete().catchError((Object _) => file);
    }
  }

  @override
  Future<String> readable(String key, Uint8List bytes) async {
    final dir = await _dir();
    final safe = key.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final file = File('${dir.path}/$safe.pdf');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  @override
  Future<void> release(String path) async {
    await close(path);
    final file = File(path);
    if (await file.exists()) await file.delete().catchError((Object _) => file);
  }
}

/// « Facture.pdf » sans caractère de contrôle ni chemin, 120 caractères au plus (règle du
/// serveur), terminé par « .pdf ».
String cleanDocumentName(String raw) {
  var name = raw.split(RegExp(r'[/\\]')).last.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
  if (name.isEmpty) name = 'Document.pdf';
  if (!name.toLowerCase().endsWith('.pdf')) name = '$name.pdf';
  if (name.length > 120) name = '${name.substring(0, 116)}.pdf';
  return name;
}
