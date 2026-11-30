import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/privio_palette.dart';
import '../../../core/theme/privio_tokens.dart';
import '../../../domain/models/app_release.dart';
import '../../../l10n/l10n.dart';
import '../../../state/data_providers.dart';
import '../../../state/update_providers.dart';

/// Lot 6.4 (ADR-060) — mises à jour : notes de version, actions (télécharger, autoriser,
/// installer) et fenêtre « Nouvelle version » affichée à l'ouverture.

/// Espaces fines insécables de la typographie française dans les notes (écrites à la main).
String frenchSpacing(String text) => text
    .replaceAllMapped(RegExp(r' ([:;!?\u00BB])'), (m) => '\u202F${m[1]}')
    .replaceAll('\u00AB ', '\u00AB\u202F');

/// Notes de une ou plusieurs versions (la plus récente d'abord).
class ReleaseNotesView extends StatelessWidget {
  const ReleaseNotesView({super.key, required this.releases, this.showVersions = false});

  final List<AppRelease> releases;

  /// Écran « À propos » : titre de chaque version (numéro et date).
  final bool showVersions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    Widget section(String title, IconData icon, List<String> lines) => Padding(
      padding: const EdgeInsets.only(top: PrivioSpacing.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: p.accentText),
              const SizedBox(width: PrivioSpacing.xs),
              Text(title, style: theme.textTheme.titleSmall),
            ],
          ),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 4),
              child: Text('•  ${frenchSpacing(l)}', style: theme.textTheme.bodyMedium),
            ),
        ],
      ),
    );
    return Column(
      key: const Key('update.notes'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final r in releases) ...[
          if (showVersions)
            Padding(
              padding: const EdgeInsets.only(top: PrivioSpacing.m),
              child: Text(
                [
                  L.t.majVersion(r.name),
                  if (r.publishedAt != null)
                    DateFormat('d MMMM y', 'fr').format(r.publishedAt!.toLocal()),
                ].join(' · '),
                style: theme.textTheme.labelLarge?.copyWith(color: p.accentText),
              ),
            ),
          for (final n in r.notes) ...[
            Padding(
              padding: const EdgeInsets.only(top: PrivioSpacing.s),
              child: Text(frenchSpacing(n.title), style: theme.textTheme.titleMedium),
            ),
            if (n.added.isNotEmpty) section(L.t.majAjouts, Icons.add_circle_outline, n.added),
            if (n.improved.isNotEmpty)
              section(L.t.majAmeliorations, Icons.auto_awesome_outlined, n.improved),
            if (n.fixed.isNotEmpty) section(L.t.majCorrections, Icons.build_outlined, n.fixed),
          ],
        ],
      ],
    );
  }
}

/// Bouton « Mettre à jour » et ses suites : données mobiles, avancement, accord Android,
/// installation, erreur.
class UpdateActions extends ConsumerWidget {
  const UpdateActions({super.key, required this.release, this.onLater});

  final AppRelease release;

  /// « Plus tard » (absent pour une version obligatoire).
  final VoidCallback? onLater;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final run = ref.watch(updateControllerProvider);
    final controller = ref.read(updateControllerProvider.notifier);
    final size = release.apks.values.isEmpty ? null : formatBytes(release.apks.values.first.bytes);
    Widget later() => TextButton(
      key: const Key('update.later'),
      onPressed: () {
        controller.reset();
        onLater?.call();
      },
      child: Text(L.t.majPlusTard),
    );
    Widget help(String text, {Key? key}) => Padding(
      padding: const EdgeInsets.only(bottom: PrivioSpacing.s),
      child: Text(text, key: key, style: theme.textTheme.bodyMedium),
    );
    final Widget body = switch (run.phase) {
      UpdatePhase.mobileData => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          help(L.t.majDonneesMobiles(size ?? ''), key: const Key('update.mobile_data')),
          FilledButton(
            key: const Key('update.force'),
            onPressed: () => unawaited(controller.start(release, force: true)),
            child: Text(L.t.majTelechargerQuandMeme),
          ),
          if (onLater != null) later(),
        ],
      ),
      UpdatePhase.downloading => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(key: const Key('update.progress'), value: run.progress),
          const SizedBox(height: PrivioSpacing.xs),
          Text(
            L.t.majTelechargement(
              '${((run.progress ?? 0) * 100).round()} %',
              formatBytes(run.received),
              formatBytes(run.total),
            ),
            style: theme.textTheme.bodySmall,
          ),
          TextButton(
            key: const Key('update.cancel'),
            onPressed: controller.cancel,
            child: Text(L.t.annuler),
          ),
        ],
      ),
      UpdatePhase.permission => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          help(L.t.majAutoriserTexte, key: const Key('update.permission')),
          FilledButton(
            key: const Key('update.allow'),
            onPressed: () => unawaited(controller.allow()),
            child: Text(L.t.majOuvrirReglage),
          ),
        ],
      ),
      UpdatePhase.installing => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          help(L.t.majInstallateurOuvert, key: const Key('update.installing')),
          OutlinedButton(
            key: const Key('update.install_again'),
            onPressed: () => unawaited(controller.start(release, force: true)),
            child: Text(L.t.majRelancerInstallation),
          ),
          if (onLater != null) later(),
        ],
      ),
      UpdatePhase.failed => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          help(
            (run.error ?? '').isEmpty ? L.t.majIndisponibleTelephone : run.error!,
            key: const Key('update.error'),
          ),
          FilledButton(
            key: const Key('update.retry'),
            onPressed: () => unawaited(controller.start(release, force: true)),
            child: Text(L.t.reessayer),
          ),
          if (onLater != null) later(),
        ],
      ),
      UpdatePhase.idle => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton.icon(
            key: const Key('update.start'),
            onPressed: () => unawaited(controller.start(release)),
            icon: const Icon(Icons.system_update_rounded),
            label: Text(size == null ? L.t.mettreAJour : L.t.majMettreAJourTaille(size)),
          ),
          if (onLater != null) later(),
        ],
      ),
    };
    return body;
  }
}

/// Fenêtre « Nouvelle version » (au-dessus de l'application, sous le verrouillage).
class UpdatePromptSheet extends ConsumerWidget {
  const UpdatePromptSheet({super.key, required this.release, required this.changes});

  final AppRelease release;
  final List<AppRelease> changes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    final dismiss = ref.read(updatePromptDismissedProvider.notifier).dismiss;
    return Material(
      color: Colors.black54,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Card(
              key: const Key('update.prompt'),
              margin: const EdgeInsets.all(PrivioSpacing.l),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              child: Padding(
                padding: const EdgeInsets.all(PrivioSpacing.l),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.system_update_rounded, color: p.accentText, size: 28),
                        const SizedBox(width: PrivioSpacing.s),
                        Expanded(
                          child: Text(L.t.majNouvelleVersion, style: theme.textTheme.titleLarge),
                        ),
                      ],
                    ),
                    const SizedBox(height: PrivioSpacing.xs),
                    Text(
                      L.t.majVersion(release.name),
                      key: const Key('update.prompt.version'),
                      style: theme.textTheme.bodySmall,
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        child: ReleaseNotesView(releases: changes.isEmpty ? [release] : changes),
                      ),
                    ),
                    const SizedBox(height: PrivioSpacing.l),
                    UpdateActions(release: release, onLater: dismiss),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
