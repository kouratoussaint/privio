import 'package:flutter/material.dart';

import 'console_moderation_tab.dart' show TemplatePicker;

/// Lot 5.11-b — motif obligatoire des décisions de la console, rendu visible : placé en haut
/// de la fenêtre, annoncé (« Motif obligatoire », compteur jusqu'au minimum) ; le bouton de
/// validation reste actif et, s'il manque quelque chose, montre le champ en erreur, y fait
/// défiler et y place le curseur au lieu de rester grisé sans explication.
const kNoteMin = 3;

/// État d'un champ requis : contrôleur, focus, ancre de défilement et erreur affichée.
class RequiredField {
  RequiredField({String text = ''}) : controller = TextEditingController(text: text);

  final TextEditingController controller;
  final focus = FocusNode();
  final anchor = GlobalKey();
  bool showError = false;

  String get text => controller.text.trim();

  /// Montre l'erreur, fait défiler jusqu'au champ et y place le curseur.
  void reveal() {
    showError = true;
    final c = anchor.currentContext;
    if (c != null) {
      Scrollable.ensureVisible(
        c,
        alignment: 0.1,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
    focus.requestFocus();
  }

  void dispose() {
    controller.dispose();
    focus.dispose();
  }
}

/// Valide les champs dans l'ordre de la fenêtre : le premier invalide est révélé.
/// Renvoie vrai si tout est bon.
bool validateFields(void Function(VoidCallback) setState, List<(RequiredField, bool)> checks) {
  for (final (field, ok) in checks) {
    if (!ok) {
      setState(field.reveal);
      return false;
    }
  }
  return true;
}

/// Champ « Motif » des décisions : motifs types puis saisie libre.
class ConsoleNoteField extends StatelessWidget {
  const ConsoleNoteField({
    super.key,
    required this.field,
    required this.fieldKey,
    required this.onChanged,
  });

  final RequiredField field;
  final Key fieldKey;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final n = field.text.characters.length;
    final ok = field.text.length >= kNoteMin;
    return Column(
      key: field.anchor,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TemplatePicker(
          kind: 'decision',
          onPick: (t) {
            field.controller.text = t;
            field.controller.selection = TextSelection.collapsed(offset: t.length);
            onChanged();
          },
        ),
        TextField(
          key: fieldKey,
          controller: field.controller,
          focusNode: field.focus,
          maxLength: 500,
          minLines: 2,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => onChanged(),
          // Compteur dans la ligne d'aide (une seule ligne, lisible sur petit écran).
          buildCounter: (context, {required currentLength, required isFocused, maxLength}) => null,
          decoration: InputDecoration(
            labelText: 'Motif obligatoire',
            helperText: ok ? 'Jamais montré · $n/500' : 'Jamais montré · $n/$kNoteMin minimum',
            helperMaxLines: 2,
            errorMaxLines: 2,
            errorText: field.showError && !ok ? 'Indiquez un motif · $n/$kNoteMin minimum' : null,
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
