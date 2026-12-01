import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/privio_palette.dart';
import '../../../core/theme/privio_tokens.dart';
import '../../../data/services/update_service.dart';
import '../../../l10n/l10n.dart';
import '../../../state/messaging_providers.dart';
import '../../../state/providers.dart';
import '../../../state/update_providers.dart';
import '../../core/widgets/settings_card.dart';
import '../../core/widgets/update_widgets.dart';

/// Lot 6.4 (ADR-060) — Réglages → « À propos de Privio » : version installée, recherche
/// d'une mise à jour, nouveautés des versions publiées.
class AboutScreen extends ConsumerWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    final version = ref.watch(appVersionProvider);
    final manifest = ref.watch(updateManifestProvider);
    final update = ref.watch(appUpdateProvider);
    final release = update.release;
    final noChannel = ref.watch(updateServiceProvider) is NoUpdateService;
    return Scaffold(
      key: const Key('about.screen'),
      appBar: AppBar(title: Text(L.t.aProposDePrivio)),
      body: ListView(
        padding: const EdgeInsets.all(PrivioSpacing.l),
        children: [
          SettingsCard(
            children: [
              ListTile(
                leading: Icon(Icons.info_outline_rounded, color: p.accentText),
                title: Text(
                  L.t.majVersion(displayVersion(version)),
                  key: const Key('about.version'),
                ),
                subtitle: Text(switch (manifest) {
                  _ when noChannel => L.t.majAucunCanal,
                  AsyncLoading() => L.t.majRecherche,
                  _ when release != null => L.t.majDisponibleVersion(displayVersion(release.name)),
                  AsyncData(value: != null) => L.t.majAJour,
                  _ => L.t.majCanalInjoignable,
                }, key: const Key('about.status')),
              ),
              if (!noChannel) ...[
                const SettingsDivider(),
                ListTile(
                  key: const Key('about.check'),
                  leading: Icon(Icons.refresh_rounded, color: p.accentText),
                  title: Text(L.t.rechercherMaj),
                  onTap: () => ref.invalidate(updateManifestProvider),
                ),
              ],
            ],
          ),
          if (release != null) ...[
            const SizedBox(height: PrivioSpacing.l),
            UpdateActions(release: release),
          ],
          if (manifest.value case final m? when m.history.isNotEmpty) ...[
            SettingsSectionTitle(L.t.nouveautes),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: PrivioSpacing.xs),
              child: ReleaseNotesView(releases: m.history, showVersions: true),
            ),
          ],
          const SizedBox(height: PrivioSpacing.xl),
          Text(
            L.t.majCommentCaMarche,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
