import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privio/app.dart';
import 'package:privio/data/storage/app_lock_store.dart';
import 'package:privio/domain/models/account.dart';
import 'package:privio/domain/models/console_team.dart';
import 'package:privio/domain/models/moderation.dart';
import 'package:privio/ui/features/home/home_shell.dart';

import '../helpers/console_nav.dart';
import '../helpers/fakes.dart';

/// Lot 5.11 — la console a la main sur les comptes et les groupes (sans lire les messages) ;
/// motif obligatoire, « SUPPRIMER » pour l'irréversible, rôles.
const _pin = '258014';

TestDeps _deps({ConsoleRole role = ConsoleRole.owner}) =>
    TestDeps(
        auth: FakeAuthService(signedIn: true),
        flags: FakeLocalFlags(onboarding: true, permissions: true),
      )
      ..admin.admin = true
      ..admin.role = role
      ..admin.staffTwoStep = true
      ..admin.accounts['u2'] = _bob
      ..api.account = const Account(
        userId: 'u1',
        phoneE164: '+22670000001',
        phoneDiscoverable: false,
        profile: Profile(handle: 'toussaint_bf', displayName: 'Toussaint'),
      );

final _bob = ConsoleAccount(
  userId: 'u2',
  handle: 'bob_ouaga',
  displayName: 'Bob Ouédraogo',
  createdAt: DateTime(2026, 11, 1),
  lastSeenDay: DateTime(2026, 11, 13),
  platform: 'android',
  appVersion: '0.1.0+30',
  pushEnabled: true,
  directs: 4,
  groups: 2,
  phoneE164: '+22670000002',
);

Future<void> _type(WidgetTester tester, String pin) async {
  for (final d in pin.split('')) {
    await tester.tap(find.byKey(Key('pin.$d')));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _openConsole(WidgetTester tester, TestDeps deps, String section) async {
  final salt = List<int>.generate(16, (i) => i);
  deps.lockStore.config = AppLockConfig(
    enabled: true,
    delaySeconds: 3600,
    salt: base64Encode(salt),
    hash: await const FastPinHasher().hash(_pin, salt, 1),
  );
  await tester.pumpWidget(
    ProviderScope(overrides: deps.overrides, retry: (_, _) => null, child: const PrivioApp()),
  );
  await tester.pumpAndSettle();
  await _type(tester, _pin);
  await tester.tap(
    find.descendant(of: find.byType(PrivioNavBar), matching: find.text('Paramètres')),
  );
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.byKey(const Key('settings.console')),
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.ensureVisible(find.byKey(const Key('settings.console')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('settings.console')));
  await tester.pumpAndSettle();
  await _type(tester, _pin);
  await openConsoleSection(tester, section);
}

Future<void> _openBob(WidgetTester tester) async {
  await tester.enterText(find.byKey(const Key('accounts.query')), '@bob');
  await tester.tap(find.byKey(const Key('accounts.search')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('account.u2')));
  await tester.pumpAndSettle();
}

Future<void> _scrollIn(WidgetTester tester, String view, String key) async {
  await tester.scrollUntilVisible(
    find.byKey(Key(key)),
    200,
    scrollable: find.descendant(of: find.byKey(Key(view)), matching: find.byType(Scrollable)).first,
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

Future<void> _note(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('rights.note')), text);
  await tester.pump();
}

/// Lot 5.11-b : le bouton reste actif ; s'il manque quelque chose, la fenêtre reste
/// ouverte et montre le champ en erreur, avec le curseur dedans.
Future<void> _confirmRefused(WidgetTester tester, String error, String field) async {
  await _tap(tester, 'rights.confirm');
  expect(find.byKey(const Key('rights.confirm')), findsOneWidget, reason: 'fenêtre ouverte');
  expect(find.text(error), findsOneWidget);
  expect(tester.widget<TextField>(find.byKey(Key(field))).focusNode!.hasFocus, isTrue);
}

void main() {
  testWidgets('propriétaire : nom, restriction, effacer les messages, supprimer le compte', (
    tester,
  ) async {
    final deps = _deps();
    await _openConsole(tester, deps, 'accounts');
    await _openBob(tester);

    // Nom et description.
    await _scrollIn(tester, 'account.view', 'account.edit_profile');
    await _tap(tester, 'account.edit_profile');
    await tester.enterText(find.byKey(const Key('rights.profile.name')), 'Bob O.');
    await tester.pump();
    // Motif en haut, annoncé obligatoire, avec un compteur jusqu'au minimum.
    expect(find.text('Motif obligatoire'), findsOneWidget);
    expect(find.text('Jamais montré · 0/3 minimum'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('rights.note'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('rights.profile.name'))).dy),
    );
    await _confirmRefused(tester, 'Indiquez un motif · 0/3 minimum', 'rights.note');
    expect(deps.admin.profileEdits, isEmpty);
    await _note(tester, 'No');
    expect(find.text('Indiquez un motif · 2/3 minimum'), findsOneWidget);
    await _note(tester, 'Nom injurieux');
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.profileEdits.single, ('u2', 'Bob O.', null, 'Nom injurieux'));
    expect(find.text('Profil modifié.'), findsOneWidget);

    // Restriction : médias coupés 7 jours, affichée dans la fiche.
    await _scrollIn(tester, 'account.view', 'account.restrict');
    await _tap(tester, 'account.restrict');
    await _tap(tester, 'rights.restrict.groups');
    await _note(tester, 'Spam de photos');
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.restrictions['u2']?.noMedia, isTrue);
    expect(deps.admin.restrictions['u2']?.noGroups, isTrue);
    expect(find.text('Compte restreint.'), findsOneWidget);
    await _scrollIn(tester, 'account.view', 'account.restriction');
    expect(find.textContaining('médias, création de groupes coupés'), findsOneWidget);

    // Effacer ses messages : « SUPPRIMER » à taper.
    await _scrollIn(tester, 'account.view', 'account.clear_messages');
    await _tap(tester, 'account.clear_messages');
    await _note(tester, 'Messages de spam');
    await _confirmRefused(tester, 'Tapez SUPPRIMER en majuscules', 'rights.confirm_word');
    expect(deps.admin.clearedAccounts, isEmpty);
    await tester.enterText(find.byKey(const Key('rights.confirm_word')), 'SUPPRIMER');
    await tester.pump();
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.clearedAccounts.single, ('u2', 'Messages de spam'));
    expect(find.text('4 messages effacés.'), findsOneWidget);

    // Supprimer le compte : retour à la liste.
    await _scrollIn(tester, 'account.view', 'account.delete');
    await _tap(tester, 'account.delete');
    await _note(tester, 'Compte frauduleux');
    await tester.enterText(find.byKey(const Key('rights.confirm_word')), 'SUPPRIMER');
    await tester.pump();
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.deletedAccounts.single, ('u2', 'Compte frauduleux'));
    expect(find.byKey(const Key('account.view')), findsNothing);
  });

  testWidgets('modérateur : nom et restriction, mais ni effacement ni suppression', (tester) async {
    final deps = _deps(role: ConsoleRole.moderator);
    await _openConsole(tester, deps, 'accounts');
    await _openBob(tester);
    await _scrollIn(tester, 'account.view', 'account.restrict');
    expect(find.byKey(const Key('account.edit_profile')), findsOneWidget);
    expect(find.byKey(const Key('account.clear_messages')), findsNothing);
    expect(find.byKey(const Key('account.delete')), findsNothing);
  });

  testWidgets('groupes : membres et rôles, modifier, réglages, vider les messages', (tester) async {
    final deps = _deps();
    deps.admin.groupMemberLists['g1'] = const [
      ConsoleGroupMember(userId: 'd', handle: 'dani', displayName: 'Dani', role: 'owner'),
      ConsoleGroupMember(userId: 'e', handle: 'eli_bf', displayName: 'Eli', role: 'member'),
      ConsoleGroupMember(
        userId: 'u1',
        handle: 'toussaint_bf',
        displayName: 'Toussaint',
        role: 'member',
        protected: true,
      ),
    ];
    await _openConsole(tester, deps, 'groups');
    await _tap(tester, 'group.g1');
    expect(find.textContaining('jamais visibles'), findsOneWidget, reason: 'jamais les messages');

    // Membres : Eli nommée administratrice, puis propriétaire.
    await _scrollIn(tester, 'group.view', 'group.member.e');
    expect(find.text('Propriétaire'), findsOneWidget);
    await _tap(tester, 'group.member.menu.e');
    await tester.tap(find.text('Nommer administrateur'));
    await tester.pumpAndSettle();
    await _note(tester, 'Aide la propriétaire');
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.memberActions.single, ('g1', 'e', 'admin', 'Aide la propriétaire'));
    expect(find.text('Admin'), findsOneWidget);
    await _tap(tester, 'group.member.menu.e');
    await tester.tap(find.text('Transférer la propriété'));
    await tester.pumpAndSettle();
    await _note(tester, 'Dani absente');
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.memberActions.last.$3, 'owner');
    // Compte de l'équipe : jamais retiré.
    await _tap(tester, 'group.member.menu.u1');
    expect(find.text('Retirer du groupe'), findsNothing);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    // Modifier le nom ; réglages.
    await _scrollIn(tester, 'group.view', 'group.edit');
    await _tap(tester, 'group.edit');
    await tester.enterText(find.byKey(const Key('rights.group_edit.title')), 'Marché de nuit');
    await _note(tester, 'Titre trompeur');
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.groupUpdates.single.$2, 'Marché de nuit');
    expect(find.text('Marché de nuit'), findsWidgets);
    await _scrollIn(tester, 'group.view', 'group.settings');
    await _tap(tester, 'group.settings');
    await tester.ensureVisible(find.byKey(const Key('rights.posting.admins')));
    await _tap(tester, 'rights.posting.admins');
    await tester.ensureVisible(find.byKey(const Key('rights.erase.300')));
    await _tap(tester, 'rights.erase.300');
    await _note(tester, 'Trop de spam');
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.groupSettingsCalls.single, ('g1', 'admins', 'all', 300, 'Trop de spam'));

    // Vider les messages (propriétaire) : « SUPPRIMER » exigé.
    await _scrollIn(tester, 'group.view', 'group.clear');
    await _tap(tester, 'group.clear');
    await _note(tester, 'Contenu illicite');
    await _confirmRefused(tester, 'Tapez SUPPRIMER en majuscules', 'rights.confirm_word');
    expect(deps.admin.clearedGroups, isEmpty);
    await tester.enterText(find.byKey(const Key('rights.confirm_word')), 'SUPPRIMER');
    await tester.pump();
    await _tap(tester, 'rights.confirm');
    expect(deps.admin.clearedGroups.single, ('g1', 'Contenu illicite'));
    expect(find.text('12 messages effacés.'), findsOneWidget);
  });

  testWidgets('groupes, modérateur : pas de transfert ni de vidage', (tester) async {
    final deps = _deps(role: ConsoleRole.moderator);
    deps.admin.groupMemberLists['g1'] = const [
      ConsoleGroupMember(userId: 'd', handle: 'dani', displayName: 'Dani', role: 'owner'),
      ConsoleGroupMember(userId: 'e', handle: 'eli_bf', displayName: 'Eli', role: 'member'),
    ];
    await _openConsole(tester, deps, 'groups');
    await _tap(tester, 'group.g1');
    await _scrollIn(tester, 'group.view', 'group.member.e');
    expect(find.byKey(const Key('group.clear')), findsNothing);
    await _tap(tester, 'group.member.menu.e');
    expect(find.text('Transférer la propriété'), findsNothing);
    expect(find.text('Retirer du groupe'), findsOneWidget);
  });
}
