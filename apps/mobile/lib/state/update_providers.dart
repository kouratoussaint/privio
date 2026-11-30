import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors/app_failure.dart';
import '../data/services/device_services.dart' show NetKind;
import '../data/services/update_service.dart';
import '../domain/models/app_release.dart';
import 'data_providers.dart';

/// Lot 6.4 (ADR-060) — mises à jour dans l'application.

/// Canal de mise à jour (surchargé au démarrage ; sans canal : jamais de mise à jour).
final updateServiceProvider = Provider<UpdateService>((ref) => const NoUpdateService());

/// Contenu du canal, lu à chaque ouverture (relu au retour dans l'application).
final updateManifestProvider = FutureProvider<UpdateManifest?>(
  (ref) => ref.watch(updateServiceProvider).fetchManifest(),
);

/// Fenêtre « Nouvelle version » : écartée par « Plus tard » jusqu'à la prochaine ouverture.
class UpdatePrompt extends Notifier<bool> {
  @override
  bool build() => false;

  void dismiss() => state = true;

  /// Nouvelle ouverture de Privio : la fenêtre peut revenir.
  void reopen() => state = false;
}

final updatePromptDismissedProvider = NotifierProvider<UpdatePrompt, bool>(UpdatePrompt.new);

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
  const UpdateRun({this.phase = UpdatePhase.idle, this.received = 0, this.total = 0, this.error});

  final UpdatePhase phase;
  final int received;
  final int total;
  final String? error;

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
        onProgress: (r, t) =>
            state = UpdateRun(phase: UpdatePhase.downloading, received: r, total: t),
        cancelled: () => _cancel,
      );
    } on UpdateCancelled {
      state = const UpdateRun();
      return;
    } on Object catch (e) {
      state = UpdateRun(phase: UpdatePhase.failed, error: toAppFailure(e).message);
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
      return;
    }
    state = const UpdateRun(phase: UpdatePhase.installing);
    try {
      await service.install(path);
    } on Object catch (e) {
      state = UpdateRun(phase: UpdatePhase.failed, error: toAppFailure(e).message);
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
