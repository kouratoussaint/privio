import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/theme/privio_tokens.dart';
import '../../../domain/models/console_team.dart';
import '../../../state/console_providers.dart';
import '../../../state/moderation_providers.dart';
import '../../core/widgets/settings_card.dart';
import 'console_note.dart';
import 'console_ui.dart';

/// Lot 5.11 (ADR-068) — la console a la main sur les comptes et les groupes, sans jamais
/// lire les messages. Chaque décision demande un motif interne (journalisé, jamais
/// montré) ; les actions irréversibles demandent en plus de taper « SUPPRIMER ».
/// Lot 5.11-b : le motif est en haut de chaque fenêtre et le bouton reste actif (il montre
/// ce qui manque au lieu d'être grisé).

/// Décision simple ou irréversible : texte d'effet, motif, et « SUPPRIMER » à taper si
/// [confirmWord]. Renvoie le motif.
class RightsDecisionDialog extends StatefulWidget {
  const RightsDecisionDialog({
    super.key,
    required this.title,
    required this.target,
    required this.effect,
    this.confirmWord = false,
    this.danger = false,
  });

  final String title;
  final String target;
  final String effect;
  final bool confirmWord;
  final bool danger;

  @override
  State<RightsDecisionDialog> createState() => _RightsDecisionDialogState();
}

class _RightsDecisionDialogState extends State<RightsDecisionDialog> {
  final _note = RequiredField();
  final _word = RequiredField();

  @override
  void dispose() {
    _note.dispose();
    _word.dispose();
    super.dispose();
  }

  bool get _wordOk => _word.text == 'SUPPRIMER';

  void _confirm() {
    if (validateFields(setState, [
      (_note, _note.text.length >= kNoteMin),
      if (widget.confirmWord) (_word, _wordOk),
    ])) {
      Navigator.pop(context, _note.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      key: const Key('rights.dialog'),
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.target, style: theme.textTheme.titleSmall),
            const SizedBox(height: PrivioSpacing.s),
            Text(
              widget.effect,
              style: theme.textTheme.bodySmall?.copyWith(
                color: widget.danger ? theme.colorScheme.error : null,
              ),
            ),
            const SizedBox(height: PrivioSpacing.m),
            ConsoleNoteField(
              field: _note,
              fieldKey: const Key('rights.note'),
              onChanged: () => setState(() {}),
            ),
            if (widget.confirmWord)
              TextField(
                key: const Key('rights.confirm_word'),
                controller: _word.controller,
                focusNode: _word.focus,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Tapez SUPPRIMER pour confirmer',
                  errorText: _word.showError && !_wordOk ? 'Tapez SUPPRIMER en majuscules' : null,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
        FilledButton(
          key: const Key('rights.confirm'),
          style: widget.danger
              ? FilledButton.styleFrom(backgroundColor: theme.colorScheme.error)
              : null,
          onPressed: _confirm,
          child: const Text('Confirmer'),
        ),
      ],
    );
  }
}

/// Nom affiché et description d'un compte.
class ProfileEditDialog extends StatefulWidget {
  const ProfileEditDialog({super.key, required this.target, required this.name});

  final String target;
  final String name;

  @override
  State<ProfileEditDialog> createState() => _ProfileEditDialogState();
}

class _ProfileEditDialogState extends State<ProfileEditDialog> {
  late final _name = RequiredField(text: widget.name);
  final _about = TextEditingController();
  bool _clearAbout = false;
  final _note = RequiredField();

  @override
  void dispose() {
    _name.dispose();
    _about.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('rights.profile'),
      title: const Text('Modifier le nom et la description'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.target, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: PrivioSpacing.s),
            ConsoleNoteField(
              field: _note,
              fieldKey: const Key('rights.note'),
              onChanged: () => setState(() {}),
            ),
            TextField(
              key: const Key('rights.profile.name'),
              controller: _name.controller,
              focusNode: _name.focus,
              maxLength: 40,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Nom affiché',
                errorText: _name.showError && _name.text.isEmpty ? 'Indiquez un nom' : null,
              ),
            ),
            TextField(
              key: const Key('rights.profile.about'),
              controller: _about,
              enabled: !_clearAbout,
              maxLength: 140,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Nouvel «\u202FÀ propos\u202F» (vide\u202F: inchangé)',
              ),
            ),
            CheckboxListTile(
              key: const Key('rights.profile.clear_about'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Effacer l’«\u202FÀ propos\u202F» actuel'),
              value: _clearAbout,
              onChanged: (v) => setState(() => _clearAbout = v ?? false),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
        FilledButton(
          key: const Key('rights.confirm'),
          onPressed: () {
            if (!validateFields(setState, [
              (_note, _note.text.length >= kNoteMin),
              (_name, _name.text.isNotEmpty),
            ])) {
              return;
            }
            Navigator.pop(context, (
              _name.text,
              // null : inchangé ; '' : effacé.
              _clearAbout ? '' : (_about.text.trim().isEmpty ? null : _about.text.trim()),
              _note.text,
            ));
          },
          child: const Text('Enregistrer'),
        ),
      ],
    );
  }
}

/// Restreindre un compte sans le suspendre : médias, création de groupes, durée.
class RestrictionDialog extends StatefulWidget {
  const RestrictionDialog({super.key, required this.target, this.current});

  final String target;
  final ConsoleRestriction? current;

  @override
  State<RestrictionDialog> createState() => _RestrictionDialogState();
}

class _RestrictionDialogState extends State<RestrictionDialog> {
  late bool _media = widget.current?.noMedia ?? true;
  late bool _groups = widget.current?.noGroups ?? false;
  int? _days = 7;
  final _note = RequiredField();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lifting = !_media && !_groups;
    return AlertDialog(
      key: const Key('rights.restrict'),
      title: const Text('Restreindre le compte'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.target, style: theme.textTheme.titleSmall),
            const SizedBox(height: PrivioSpacing.s),
            Text(
              'La personne peut toujours lire et écrire du texte. Ce qui est coupé lui est '
              'refusé avec un message, sans motif.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: PrivioSpacing.s),
            ConsoleNoteField(
              field: _note,
              fieldKey: const Key('rights.note'),
              onChanged: () => setState(() {}),
            ),
            SwitchListTile(
              key: const Key('rights.restrict.media'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Plus de médias'),
              subtitle: const Text('Photos, vocaux, vidéos, documents, GIF, autocollants'),
              value: _media,
              onChanged: (v) => setState(() => _media = v),
            ),
            SwitchListTile(
              key: const Key('rights.restrict.groups'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Plus de création de groupes'),
              value: _groups,
              onChanged: (v) => setState(() => _groups = v),
            ),
            if (!lifting)
              Wrap(
                spacing: PrivioSpacing.s,
                children: [
                  for (final (d, label) in const [
                    (1, '24 h'),
                    (7, '7 jours'),
                    (30, '30 jours'),
                    (null, 'Sans limite'),
                  ])
                    consoleChip(
                      context,
                      key: Key('rights.restrict.days.${d ?? 0}'),
                      label: label,
                      selected: _days == d,
                      onTap: () => setState(() => _days = d),
                    ),
                ],
              )
            else
              Text(
                'Rien de coupé : la restriction sera levée.',
                key: const Key('rights.restrict.lift'),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
        FilledButton(
          key: const Key('rights.confirm'),
          onPressed: () {
            if (validateFields(setState, [(_note, _note.text.length >= kNoteMin)])) {
              Navigator.pop(context, (_media, _groups, _days, _note.text));
            }
          },
          child: Text(lifting ? 'Lever' : 'Restreindre'),
        ),
      ],
    );
  }
}

/// Nom, description et photo d'un groupe.
class GroupEditDialog extends StatefulWidget {
  const GroupEditDialog({super.key, required this.group});

  final ConsoleGroup group;

  @override
  State<GroupEditDialog> createState() => _GroupEditDialogState();
}

class _GroupEditDialogState extends State<GroupEditDialog> {
  late final _title = RequiredField(text: widget.group.title);
  late final _desc = TextEditingController(text: widget.group.description ?? '');
  bool _removePhoto = false;
  final _note = RequiredField();

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('rights.group_edit'),
      title: const Text('Modifier le groupe'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Les membres voient « Privio a renommé le groupe… ».',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: PrivioSpacing.s),
            ConsoleNoteField(
              field: _note,
              fieldKey: const Key('rights.note'),
              onChanged: () => setState(() {}),
            ),
            TextField(
              key: const Key('rights.group_edit.title'),
              controller: _title.controller,
              focusNode: _title.focus,
              maxLength: 60,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Nom du groupe',
                errorText: _title.showError && _title.text.isEmpty ? 'Indiquez un nom' : null,
              ),
            ),
            TextField(
              key: const Key('rights.group_edit.description'),
              controller: _desc,
              maxLength: 300,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Description'),
            ),
            if (widget.group.hasPhoto)
              CheckboxListTile(
                key: const Key('rights.group_edit.photo'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Retirer la photo du groupe'),
                value: _removePhoto,
                onChanged: (v) => setState(() => _removePhoto = v ?? false),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
        FilledButton(
          key: const Key('rights.confirm'),
          onPressed: () {
            if (!validateFields(setState, [
              (_note, _note.text.length >= kNoteMin),
              (_title, _title.text.isNotEmpty),
            ])) {
              return;
            }
            Navigator.pop(context, (_title.text, _desc.text.trim(), _removePhoto, _note.text));
          },
          child: const Text('Enregistrer'),
        ),
      ],
    );
  }
}

/// Réglages d'un groupe : qui écrit, qui modifie les infos, effacer après lecture.
class GroupSettingsDialog extends StatefulWidget {
  const GroupSettingsDialog({super.key, required this.group});

  final ConsoleGroup group;

  @override
  State<GroupSettingsDialog> createState() => _GroupSettingsDialogState();
}

class _GroupSettingsDialogState extends State<GroupSettingsDialog> {
  late String _posting = widget.group.posting == 'admins' ? 'admins' : 'all';
  late String _info = widget.group.infoEditing;
  late int _erase = widget.group.readEraseSeconds ?? 0;
  final _note = RequiredField();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Widget _chips(
    String label,
    List<(Object, String)> items,
    Object value,
    String key,
    void Function(Object) onTap,
  ) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: PrivioSpacing.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.labelLarge),
          const SizedBox(height: PrivioSpacing.xs),
          Wrap(
            spacing: PrivioSpacing.s,
            runSpacing: PrivioSpacing.xs,
            children: [
              for (final (v, l) in items)
                consoleChip(
                  context,
                  key: Key('$key.$v'),
                  label: l,
                  selected: value == v,
                  onTap: () => setState(() => onTap(v)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: const Key('rights.group_settings'),
    title: const Text('Réglages du groupe'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.group.title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: PrivioSpacing.s),
          ConsoleNoteField(
            field: _note,
            fieldKey: const Key('rights.note'),
            onChanged: () => setState(() {}),
          ),
          const SizedBox(height: PrivioSpacing.s),
          _chips(
            'Qui peut écrire',
            const [('all', 'Tous les membres'), ('admins', 'Administrateurs')],
            _posting,
            'rights.posting',
            (v) => _posting = v as String,
          ),
          _chips(
            'Qui modifie le nom et la photo',
            const [('all', 'Tous les membres'), ('admins', 'Administrateurs')],
            _info,
            'rights.info',
            (v) => _info = v as String,
          ),
          _chips(
            'Effacer après lecture',
            const [(0, 'Non'), (30, '30 s'), (300, '5 min'), (3600, '1 h')],
            _erase,
            'rights.erase',
            (v) => _erase = v as int,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
      FilledButton(
        key: const Key('rights.confirm'),
        onPressed: () {
          if (validateFields(setState, [(_note, _note.text.length >= kNoteMin)])) {
            Navigator.pop(context, (_posting, _info, _erase, _note.text));
          }
        },
        child: const Text('Enregistrer'),
      ),
    ],
  );
}

/// Membres d'un groupe et leurs rôles ; retirer, nommer ou retirer un administrateur,
/// transférer la propriété (propriétaire de la console).
class GroupMembersCard extends ConsumerStatefulWidget {
  const GroupMembersCard({super.key, required this.group, required this.onChanged});

  final ConsoleGroup group;
  final VoidCallback onChanged;

  @override
  ConsumerState<GroupMembersCard> createState() => _GroupMembersCardState();
}

class _GroupMembersCardState extends ConsumerState<GroupMembersCard> {
  bool _busy = false;

  Future<void> _act(ConsoleGroupMember m, String action) async {
    final target = '@${m.handle} · ${m.displayName} · ${widget.group.title}';
    final (title, effect) = switch (action) {
      'remove' => (
        'Retirer du groupe',
        'La personne quitte le groupe tout de suite et ne peut le rejoindre que par une '
            'nouvelle invitation. Les membres voient « Privio a retiré… ».',
      ),
      'admin' => ('Nommer administrateur', 'La personne pourra gérer les membres et les réglages.'),
      'member' => ('Retirer le rôle d’administrateur', 'La personne redevient simple membre.'),
      _ => (
        'Transférer la propriété',
        'La personne devient propriétaire du groupe\u202F; l’ancien propriétaire reste administrateur.',
      ),
    };
    final note = await showDialog<String>(
      context: context,
      builder: (_) => RightsDecisionDialog(
        title: title,
        target: target,
        effect: effect,
        danger: action == 'remove',
      ),
    );
    if (note == null || !mounted) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(adminApiProvider).groupMember(widget.group.id, m.userId, action, note);
      ref.invalidate(consoleGroupMembersProvider(widget.group.id));
      widget.onChanged();
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(switch (action) {
            'remove' => 'Membre retiré.',
            'admin' => 'Administrateur nommé.',
            'member' => 'Rôle d’administrateur retiré.',
            _ => 'Propriété transférée.',
          }),
        ),
      );
    } on Object catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(toAppFailure(e).message)));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final members = ref.watch(consoleGroupMembersProvider(widget.group.id));
    final owner = ref.watch(consoleMeProvider).value?.role.isOwner ?? false;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(PrivioSpacing.l, PrivioSpacing.l, PrivioSpacing.l, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Membres', style: theme.textTheme.titleMedium),
          const SizedBox(height: PrivioSpacing.s),
          switch (members) {
            AsyncData(:final value) => SettingsCard(
              key: const Key('group.members'),
              children: [
                for (final (i, m) in value.indexed) ...[
                  if (i > 0) const SettingsDivider(),
                  ListTile(
                    key: Key('group.member.${m.userId}'),
                    title: Text(m.displayName),
                    subtitle: Text('@${m.handle}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (m.role != 'member')
                          Text(
                            m.role == 'owner' ? 'Propriétaire' : 'Admin',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        PopupMenuButton<String>(
                          key: Key('group.member.menu.${m.userId}'),
                          enabled: !_busy,
                          tooltip: 'Actions',
                          onSelected: (a) => _act(m, a),
                          itemBuilder: (_) => [
                            if (m.role == 'member')
                              const PopupMenuItem(
                                value: 'admin',
                                child: Text('Nommer administrateur'),
                              ),
                            if (m.role == 'admin')
                              const PopupMenuItem(
                                value: 'member',
                                child: Text('Retirer le rôle d’administrateur'),
                              ),
                            if (owner && m.role != 'owner')
                              const PopupMenuItem(
                                value: 'owner',
                                child: Text('Transférer la propriété'),
                              ),
                            if (!m.protected)
                              const PopupMenuItem(
                                value: 'remove',
                                child: Text('Retirer du groupe'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            AsyncError(:final error) => Text(toAppFailure(error).message),
            _ => const LinearProgressIndicator(),
          },
        ],
      ),
    );
  }
}

/// « 7 jours » / « sans limite » pour une restriction.
String restrictionLabel(ConsoleRestriction r) {
  final what = [if (r.noMedia) 'médias', if (r.noGroups) 'création de groupes'].join(', ');
  if (r.until == null) return '$what coupés, sans limite';
  final l = r.until!.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '$what coupés jusqu’au ${two(l.day)}/${two(l.month)}';
}
