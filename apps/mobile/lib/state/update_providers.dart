import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors/app_failure.dart';
import '../data/services/device_services.dart' show NetKind;
import '../data/services/update_service.dart';
import '../domain/models/app_release.dart';
import 'data_providers.dart';
import 'messaging_providers.dart' show buildNumberOf;
import 'providers.dart';

/// Lot 6.4 (ADR-060) — mises à jour dans l'application.

/// Canal de mise à jour (surchargé au démarrage ; sans canal : jamais de mise à jour).
final updateServiceProvider = Provider<UpdateService>((ref) => const NoUpdateService());

/// Contenu du canal, lu à chaque ouverture (relu au retour dans l'application).
/// Lot 7.8 : à la même occasion, les APK d'une version déjà installée sont effacés.
final updateManifestProvider = FutureProvider<UpdateManifest?>((ref) {
  final service = ref.watch(updateServiceProvider);
  final build = buildNumberOf(ref.watch(appVersionProvider));
  if (build != null) unawaited(service.cleanup(build).catchError((Object _) {}));
  return service.fetchManifest();
});

/// Durée pendant laquelle « Plus tard » écarte la fenêtre pour une même version.
const kUpdateLaterDelay = Duration(hours: 24);

/// « Plus tard » mémorisé : version écartée et moment (survit à la fermeture de Privio).
final updateLaterProvider = FutureProvider<({int build, DateTime at})?>((ref) async {
  final raw = await ref.watch(localFlagsProvider).updateLater();
  final parts = raw?.split(':');
  if (parts == null || parts.length != 2) return null;
  final build = int.tryParse(parts[0]);
  final ms = int.tryParse(parts[1]);
  if (build == null || ms == null) return null;
  return (build: build, at: DateTime.fromMillisecondsSinceEpoch(ms));
});

/// Fenêtre « Nouvelle version » : `auto` (montrée sauf « Plus tard » récent pour cette
/// version), `dismissed` (« Plus tard » touché), `forced` (rouverte depuis le bandeau).
enum UpdatePromptMode { auto, dismissed, forced, hidden }

class UpdatePrompt extends Notifier<UpdatePromptMode> {
  @override
  UpdatePromptMode build() => UpdatePromptMode.auto;

  /// « Plus tard » : la fenêtre ne revient pas pour cette version avant 24 h (lot 7.8).
  Future<void> dismiss(int build) async {
    state = UpdatePromptMode.dismissed;
    final now = DateTime.now().millisecondsSinceEpoch;
    await ref.read(localFlagsProvider).setUpdateLater('$build:$now');
    ref.invalidate(updateLaterProvider);
  }

  /// Bandeau « Mettre à jour » : la fenêtre revient tout de suite.
  void reopen() => state = UpdatePromptMode.forced;

  /// Lot 6.6 : « Continuer dans Privio » pendant le téléchargement : la fenêtre se ferme,
  /// le téléchargement continue (avancement dans le bandeau).
  void hide() => state = UpdatePromptMode.hidden;

  /// Retour dans Privio après une longue absence : nouvelle « ouverture ».
  void resume() => state = UpdatePromptMode.auto;

  /// La fenêtre doit-elle s'afficher pour [build] ?
  bool shows(int build, ({int build, DateTime at})? later, DateTime now) => switch (state) {
    UpdatePromptMode.forced => true,
    UpdatePromptMode.dismissed || UpdatePromptMode.hidden => false,
    UpdatePromptMode.auto =>
      later == null || later.build < build || now.difference(later.at) >= kUpdateLaterDelay,
  };
}

final updatePromptDismissedProvider = NotifierProvider<UpdatePrompt, UpdatePromptMode>(
  UpdatePrompt.new,
);

enum UpdatePhase {
  idle,

  /// Données mobiles : confirmation demandée avant de télécharger.
  mobileData,
  downloading,

  /// Android attend l'accord « Installer des applis inconnues ».
  permission,

  /// Installateur d'Android ouvert.
  installing,
  failed,
}

class UpdateRun {
  const UpdateRun({
    this.phase = UpdatePhase.idle,
    this.received = 0,
    this.total = 0,
    this.error,
    this.background = false,
  });

  final UpdatePhase phase;
  final int received;
  final int total;
  final String? error;

  /// Lot 6.6 : le téléchargement continue Privio fermé (gestionnaire d'Android).
  final bool background;

  double? get progress => total <= 0 ? null : (received / total).clamp(0.0, 1.0);
  bool get busy =>
      phase == UpdatePhase.downloading ||
      phase == UpdatePhase.permission ||
      phase == UpdatePhase.installing;
}

/// Télécharger, vérifier, installer.
class UpdateController extends Notifier<UpdateRun> {
  bool _cancel = false;
  String? _path;

  @override
  UpdateRun build() => const UpdateRun();

  /// Lance la mise à jour vers [release] ; en données mobiles, demande d'abord
  /// confirmation (sauf [force]).
  Future<void> start(AppRelease release, {bool force = false}) async {
    if (state.phase == UpdatePhase.downloading) return;
    final service = ref.read(updateServiceProvider);
    final abi = await service.abi();
    final apk = abi == null ? null : release.apks[abi];
    if (apk == null) {
      state = const UpdateRun(phase: UpdatePhase.failed, error: '');
      return;
    }
    if (!force && await ref.read(networkMonitorProvider).current() == NetKind.mobile) {
      state = UpdateRun(phase: UpdatePhase.mobileData, total: apk.bytes);
      return;
    }
    _cancel = false;
    state = UpdateRun(phase: UpdatePhase.downloading, total: apk.bytes);
    try {
      _path = await service.download(
        apk,
        'privio-${release.build}-$abi.apk',
        onProgress: (r, t) => state = UpdateRun(
          phase: UpdatePhase.downloading,
          received: r,
          total: t,
          background: service.inBackground,
        ),
        cancelled: () => _cancel,
      );
    } on UpdateCancelled {
      state = const UpdateRun();
      return;
    } on Object catch (e) {
      state = UpdateRun(phase: UpdatePhase.failed, error: toAppFailure(e).message);
      _show();
      return;
    }
    countData(ref, received: apk.bytes, kind: 'other');
    await _install();
  }

  Future<void> _install() async {
    final service = ref.read(updateServiceProvider);
    final path = _path;
    if (path == null) return;
    if (!await service.canInstall()) {
      state = const UpdateRun(phase: UpdatePhase.permission);
      _show();
      return;
    }
    state = const UpdateRun(phase: UpdatePhase.installing);
    _show();
    try {
      await service.install(path);
    } on Object catch (e) {
      state = UpdateRun(phase: UpdatePhase.failed, error: toAppFailure(e).message);
    }
  }

  /// Fenêtre masquée pendant le téléchargement : elle revient pour la suite (accord
  /// Android, installation, erreur).
  void _show() {
    final prompt = ref.read(updatePromptDismissedProvider.notifier);
    if (ref.read(updatePromptDismissedProvider) == UpdatePromptMode.hidden) prompt.reopen();
  }

  /// Lot 6.6 : à l'ouverture de Privio, reprend un téléchargement confié à Android : en
  /// cours (l'avancement s'affiche), ou terminé si Privio a été ouvert depuis la
  /// notification « Mise à jour prête » (vérification puis installateur).
  Future<void> attach(AppRelease release) async {
    if (state.busy) return;
    final service = ref.read(updateServiceProvider);
    final tapped = await service.takeReadyTap();
    final abi = await service.abi();
    if (abi == null || release.apks[abi] == null) return;
    final known = await service.downloadState('privio-${release.build}-$abi.apk');
    if (known == 'running' || (known == 'done' && tapped)) {
      if (tapped) ref.read(updatePromptDismissedProvider.notifier).reopen();
      await start(release, force: true);
    }
  }

  /// Ouvre le réglage Android ; au retour dans Privio, [resumed] reprend l'installation.
  Future<void> allow() => ref.read(updateServiceProvider).openInstallSettings();

  /// Retour dans Privio (après le réglage ou l'installateur).
  Future<void> resumed() async {
    if (state.phase == UpdatePhase.permission) await _install();
  }

  void cancel() {
    _cancel = true;
    if (state.phase != UpdatePhase.downloading) state = const UpdateRun();
  }

  void reset() => state = const UpdateRun();
}

final updateControllerProvider = NotifierProvider<UpdateController, UpdateRun>(
  UpdateController.new,
);
