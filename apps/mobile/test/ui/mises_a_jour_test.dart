import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privio/app.dart';
import 'package:privio/core/errors/app_failure.dart';
import 'package:privio/data/services/device_services.dart' show NetKind;
import 'package:privio/domain/models/account.dart';
import 'package:privio/domain/models/app_release.dart';
import 'package:privio/ui/features/home/home_shell.dart' show PrivioNavBar;
import 'package:privio/ui/core/widgets/update_widgets.dart';

import '../helpers/fakes.dart';
import '../helpers/settings_nav.dart';

/// Lot 6.4 (ADR-060) — mises à jour dans l'application : vérifiées à chaque ouverture,
/// note de version (ajouts, améliorations, corrections), téléchargement (données mobiles,
/// avancement, annulation), accord Android, installation, version obligatoire, « À propos ».
TestDeps _deps({String version = '0.1.0+100', UpdateManifest? manifest}) =>
    TestDeps(
        auth: FakeAuthService(signedIn: true),
        flags: FakeLocalFlags(onboarding: true, permissions: true),
      )
      ..appVersion = version
      ..updates.manifest = manifest
      ..api.account = const Account(
        userId: 'u1',
        phoneE164: '+22670000001',
        phoneDiscoverable: false,
        profile: Profile(handle: 'toussaint_bf', displayName: 'Toussaint'),
      );

Future<void> _start(WidgetTester tester, TestDeps deps) async {
  await tester.pumpWidget(
    ProviderScope(overrides: deps.overrides, retry: (_, _) => null, child: const PrivioApp()),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('à l’ouverture : nouvelle version proposée avec sa note ; « Plus tard »', (
    tester,
  ) async {
    final deps = _deps(manifest: testManifest());
    await _start(tester, deps);
    expect(deps.updates.fetches, 1, reason: 'vérifiée à l’ouverture');
    expect(find.byKey(const Key('update.prompt')), findsOneWidget);
    expect(find.text('Version 0.1.0+105'), findsOneWidget);
    expect(find.text('Mises à jour dans l’application'), findsOneWidget);
    expect(find.text('Ajouts'), findsWidgets);
    expect(find.text('Améliorations'), findsWidgets);
    expect(find.text('Corrections'), findsWidgets);
    expect(find.textContaining('Documents PDF'), findsOneWidget, reason: 'versions manquées');
    expect(find.textContaining('Vidéos'), findsNothing, reason: 'déjà installée (40 < 100)');
    expect(find.textContaining('Mettre à jour (45'), findsOneWidget);

    await _tap(tester, 'update.later');
    expect(find.byKey(const Key('update.prompt')), findsNothing);
    // Le bandeau reste ; « Mettre à jour » rouvre la fenêtre.
    expect(find.byKey(const Key('update.banner')), findsOneWidget);
    await _tap(tester, 'update.banner.open');
    expect(find.byKey(const Key('update.prompt')), findsOneWidget);
  });

  testWidgets('Wi-Fi : téléchargement, accord Android demandé une fois, installation', (
    tester,
  ) async {
    final deps = _deps(manifest: testManifest());
    deps.network.kind = NetKind.wifi;
    deps.updates.allowed = false;
    final hold = deps.updates.hold = Completer<void>();
    await _start(tester, deps);
    await tester.tap(find.byKey(const Key('update.start')));
    await tester.pump();
    expect(find.byKey(const Key('update.progress')), findsOneWidget);
    expect(find.textContaining('50 %'), findsOneWidget);
    hold.complete();
    await tester.pumpAndSettle();
    expect(deps.updates.downloaded, ['privio-105-arm64.apk'], reason: 'APK du processeur');

    expect(find.byKey(const Key('update.permission')), findsOneWidget);
    await _tap(tester, 'update.allow');
    expect(deps.updates.settingsOpened, 1);
    // Retour dans Privio après avoir donné l'accord.
    deps.updates.allowed = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(deps.updates.installed, ['/tmp/privio_update/privio-105-arm64.apk']);
    expect(find.byKey(const Key('update.installing')), findsOneWidget);
  });

  testWidgets('données mobiles : taille annoncée, confirmation avant de télécharger', (
    tester,
  ) async {
    final deps = _deps(manifest: testManifest());
    deps.network.kind = NetKind.mobile;
    await _start(tester, deps);
    await _tap(tester, 'update.start');
    expect(find.byKey(const Key('update.mobile_data')), findsOneWidget);
    expect(find.textContaining('45 Mo'), findsWidgets);
    expect(deps.updates.downloaded, isEmpty);
    await _tap(tester, 'update.force');
    expect(deps.updates.downloaded, hasLength(1));
    expect(deps.updates.installed, hasLength(1));
  });

  testWidgets('fichier abîmé : message, « Réessayer » ; annulation pendant le téléchargement', (
    tester,
  ) async {
    final deps = _deps(manifest: testManifest());
    deps.network.kind = NetKind.wifi;
    deps.updates.downloadFailure = const AppFailure(FailureCode.updateCorrupted);
    await _start(tester, deps);
    await _tap(tester, 'update.start');
    expect(find.textContaining('abîmé'), findsOneWidget);
    deps.updates.downloadFailure = null;
    final hold = deps.updates.hold = Completer<void>();
    await tester.tap(find.byKey(const Key('update.retry')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('update.cancel')));
    hold.complete();
    await tester.pumpAndSettle();
    expect(deps.updates.installed, isEmpty);
    expect(find.byKey(const Key('update.start')), findsOneWidget);
  });

  testWidgets('version obligatoire : seul l’écran de mise à jour, avec la note', (tester) async {
    final deps = _deps(manifest: testManifest(min: 105));
    deps.network.kind = NetKind.wifi;
    await _start(tester, deps);
    expect(find.byKey(const Key('update.required')), findsOneWidget);
    expect(find.byKey(const Key('update.prompt')), findsNothing);
    expect(find.byKey(const Key('update.later')), findsNothing, reason: 'pas de « Plus tard »');
    expect(find.text('Mises à jour dans l’application'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('update.start')));
    await _tap(tester, 'update.start');
    expect(deps.updates.installed, hasLength(1));
  });

  testWidgets('à jour : rien ; téléphone sans APK adapté : message', (tester) async {
    final deps = _deps(version: '0.1.0+105', manifest: testManifest());
    await _start(tester, deps);
    expect(find.byKey(const Key('update.prompt')), findsNothing);
    expect(find.byKey(const Key('update.banner')), findsNothing);

    final other = _deps(manifest: testManifest())..updates.abiName = null;
    other.network.kind = NetKind.wifi;
    await _start(tester, other);
    await _tap(tester, 'update.start');
    expect(find.text('Cette mise à jour n’existe pas pour votre téléphone.'), findsOneWidget);
  });

  testWidgets('Réglages → À propos : version, recherche, nouveautés des versions', (tester) async {
    final deps = _deps(version: '0.1.0+105', manifest: testManifest());
    await _start(tester, deps);
    await tester.tap(
      find.descendant(of: find.byType(PrivioNavBar), matching: find.text('Paramètres')),
    );
    await tester.pumpAndSettle();
    await openSettingsEntry(tester, 'settings.app_about');
    expect(find.text('Version 0.1.0+105'), findsWidgets);
    expect(find.text('Privio est à jour.'), findsOneWidget);
    expect(find.text('Documents PDF'), findsOneWidget);
    expect(find.text('Vidéos'), findsOneWidget);
    final before = deps.updates.fetches;
    await _tap(tester, 'about.check');
    expect(deps.updates.fetches, before + 1);
  });

  test('canal : lecture du fichier, versions manquées, typographie', () {
    final m = UpdateManifest.fromJson({
      'min_build': 101,
      'latest': {
        'name': '0.1.0+110',
        'build': 110,
        'published_at': '2026-11-30T21:00:00Z',
        'apk': {
          'arm64': {'url': 'https://x/a.apk', 'sha256': 'AB', 'bytes': 10},
        },
        'notes': [
          {
            'title': 'Vidéos',
            'ajouts': ['Envoyer une vidéo : une minute au plus.'],
            'ameliorations': [],
            'corrections': [],
          },
        ],
      },
      'history': [
        {'name': '0.1.0+110', 'build': 110, 'notes': []},
        {'name': '0.1.0+105', 'build': 105, 'notes': []},
        {'name': '0.1.0+90', 'build': 90, 'notes': []},
      ],
    });
    expect(m.minBuild, 101);
    expect(m.latest.apks['arm64']!.sha256, 'ab');
    expect(m.latest.notes.single.added.single, startsWith('Envoyer'));
    expect([for (final r in m.since(100)) r.build], [110, 105]);
    expect(frenchSpacing('Envoyer : vite ! « oui »'), 'Envoyer : vite ! « oui »');
  });
}
