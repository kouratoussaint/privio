import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/privio_palette.dart';
import '../../../core/theme/privio_tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/messaging_providers.dart';
import '../../../state/providers.dart';
import '../../../state/update_providers.dart';
import '../motion/motion.dart';
import 'update_widgets.dart';

/// Lot 5.7 — bandeau « Mise à jour disponible » fermé pour la session en cours (il revient
/// au prochain lancement tant que la version reste sous la version conseillée).
class DismissedUpdate extends Notifier<bool> {
  @override
  bool build() => false;

  void dismiss() => state = true;
}

final dismissedUpdateProvider = NotifierProvider<DismissedUpdate, bool>(DismissedUpdate.new);

Future<void> _openUpdate(WidgetRef ref, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https') return;
  await ref.read(openExternalUrlProvider)(uri);
}

/// En haut des listes Discussions et Groupes, sous le message d'information.
class UpdateBanner extends ConsumerWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdateProvider);
    final hidden = update.level != UpdateLevel.recommended || ref.watch(dismissedUpdateProvider);
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    return AnimatedSize(
      duration: Motion.of(context, Motion.medium),
      curve: Motion.enter,
      child: hidden
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.fromLTRB(
                PrivioSpacing.l,
                PrivioSpacing.s,
                PrivioSpacing.l,
                PrivioSpacing.xs,
              ),
              child: Material(
                key: const Key('update.banner'),
                color: theme.colorScheme.primary.withValues(alpha: dark ? 0.24 : 0.1),
                borderRadius: BorderRadius.circular(PrivioRadius.large),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
                  child: Row(
                    children: [
                      Icon(Icons.system_update_rounded, color: p.accentText),
                      const SizedBox(width: 12),
                      // Lot 7.8 : une seule ligne ; le lecteur d'écran lit la phrase entière.
                      Expanded(
                        child: Semantics(
                          label: L.t.majDisponible,
                          excludeSemantics: true,
                          child: Text(
                            // Lot 6.6 : avancement du téléchargement fenêtre masquée.
                            ref.watch(updateControllerProvider).phase == UpdatePhase.downloading
                                ? L.t.majBandeauTelechargement(
                                    '${((ref.watch(updateControllerProvider).progress ?? 0) * 100).round()}\u202F%',
                                  )
                                : L.t.majBandeau,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      if (update.release != null || update.url.isNotEmpty)
                        TextButton(
                          key: const Key('update.banner.open'),
                          onPressed: () => update.release != null
                              ? ref.read(updatePromptDismissedProvider.notifier).reopen()
                              : unawaited(_openUpdate(ref, update.url)),
                          child: Text(L.t.mettreAJour),
                        ),
                      IconButton(
                        key: const Key('update.banner.close'),
                        tooltip: L.t.fermer,
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: () => ref.read(dismissedUpdateProvider.notifier).dismiss(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

/// Recouvre l'application quand la version installée est sous la version minimale : seule
/// la mise à jour reste possible. Les réglages sont relus au retour dans l'app et par
/// « Réessayer ».
///
/// Lot 6.4 : le canal de mise à jour est relu à chaque ouverture (démarrage, retour dans
/// Privio après 30 min) ; une version plus récente ouvre la fenêtre « Nouvelle version ».
class UpdateGate extends ConsumerStatefulWidget {
  const UpdateGate({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends ConsumerState<UpdateGate> {
  late final AppLifecycleListener _lifecycle;
  DateTime _paused = DateTime.now();

  /// Retour dans Privio après ce délai : nouvelle « ouverture ».
  static const _reopenAfter = Duration(minutes: 30);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () => _paused = DateTime.now(),
      onShow: () {
        final controller = ref.read(updateControllerProvider.notifier);
        unawaited(controller.resumed());
        if (DateTime.now().difference(_paused) >= _reopenAfter &&
            !ref.read(updateControllerProvider).busy) {
          ref.invalidate(updateManifestProvider);
          ref.read(updatePromptDismissedProvider.notifier).resume();
        }
        _attach();
      },
    );
    // Lot 6.6 : téléchargement confié à Android, repris dès que la version est connue.
    ref.listenManual<AppUpdate>(appUpdateProvider, (prev, next) {
      if (next.release != null && prev?.release?.build != next.release!.build) _attach();
    }, fireImmediately: true);
  }

  void _attach() {
    final release = ref.read(appUpdateProvider).release;
    if (release != null) unawaited(ref.read(updateControllerProvider.notifier).attach(release));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final update = ref.watch(appUpdateProvider);
    final child = widget.child;
    if (update.level == UpdateLevel.required) {
      return Stack(
        children: [
          ExcludeSemantics(child: IgnorePointer(child: child)),
          Positioned.fill(
            child: Material(
              child: _UpdateRequiredView(update: update, version: ref.watch(appVersionProvider)),
            ),
          ),
        ],
      );
    }
    final release = update.release;
    final run = ref.watch(updateControllerProvider);
    ref.watch(updatePromptDismissedProvider);
    final later = ref.watch(updateLaterProvider);
    final mode = ref.watch(updatePromptDismissedProvider);
    final show =
        release != null &&
        update.level == UpdateLevel.recommended &&
        !later.isLoading &&
        ((run.busy && mode != UpdatePromptMode.hidden) ||
            ref
                .read(updatePromptDismissedProvider.notifier)
                .shows(release.build, later.value, DateTime.now()));
    if (!show) return child;
    return Stack(
      children: [
        ExcludeSemantics(child: child),
        Positioned.fill(
          child: UpdatePromptSheet(release: release, changes: update.changes),
        ),
      ],
    );
  }
}

class _UpdateRequiredView extends ConsumerWidget {
  const _UpdateRequiredView({required this.update, required this.version});

  final AppUpdate update;
  final String version;

  String get url => update.url;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(PrivioSpacing.xl),
          child: Column(
            key: const Key('update.required'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.system_update_rounded, size: 44, color: p.accentText),
              ),
              const SizedBox(height: PrivioSpacing.xl),
              Text(
                L.t.majRequiseTitre,
                style: theme.textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: PrivioSpacing.m),
              Text(
                url.isEmpty && update.release == null ? L.t.majLienAbsent : L.t.majRequiseTexte,
                style: theme.textTheme.bodyLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: PrivioSpacing.s),
              Text(
                L.t.majVersionInstallee(displayVersion(version)),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: PrivioSpacing.xl),
              // Lot 6.4 : version publiée sur le canal → notes et installation depuis Privio.
              if (update.release case final release?) ...[
                ReleaseChangesView(releases: update.changes.isEmpty ? [release] : update.changes),
                const SizedBox(height: PrivioSpacing.l),
                UpdateActions(release: release),
              ] else if (url.isNotEmpty)
                FilledButton.icon(
                  key: const Key('update.required.open'),
                  onPressed: () => unawaited(_openUpdate(ref, url)),
                  icon: const Icon(Icons.download_rounded),
                  label: Text(L.t.mettreAJour),
                ),
              TextButton(
                key: const Key('update.required.retry'),
                onPressed: () {
                  ref.invalidate(messagingRulesProvider);
                  ref.invalidate(updateManifestProvider);
                },
                child: Text(L.t.reessayer),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
