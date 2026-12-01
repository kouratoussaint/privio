import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privio/app.dart';
import 'package:privio/core/errors/app_failure.dart';
import 'package:privio/data/services/device_services.dart' show NetKind;
import 'package:privio/data/services/document_service.dart';
import 'package:privio/data/storage/local_cache.dart';
import 'package:privio/domain/models/account.dart';
import 'package:privio/domain/models/console_team.dart';
import 'package:privio/domain/models/messaging.dart';
import 'package:privio/ui/features/conversations/chat_screen.dart' show quoteLabel;
import 'package:privio/ui/features/conversations/photo_widgets.dart' show AttachTile;

import '../helpers/fakes.dart';

/// Lot 7.6 (ADR-059) — documents PDF : choisir, confirmer (nom, taille, pages), envoyer,
/// lire DANS Privio page par page ; document reçu téléchargé au toucher ; document protégé
/// refusé avant l'envoi ; compteur du jour ; interrupteur de la console.
TestDeps _deps() =>
    TestDeps(
        auth: FakeAuthService(signedIn: true),
        flags: FakeLocalFlags(onboarding: true, permissions: true),
      )
      ..api.account = const Account(
        userId: 'u1',
        phoneE164: '+22670000001',
        phoneDiscoverable: false,
        profile: Profile(handle: 'toussaint_bf', displayName: 'Toussaint'),
      );

Future<TestDeps> _openBob(WidgetTester tester, {void Function(TestDeps)? before}) async {
  final d = _deps();
  await d.messaging.startDirectConversation('u2');
  before?.call(d);
  await tester.pumpWidget(
    ProviderScope(overrides: d.overrides, retry: (_, _) => null, child: const PrivioApp()),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('conversation.conv-bob')));
  await tester.pumpAndSettle();
  return d;
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

String _snack(WidgetTester tester) => tester
    .widget<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)))
    .data!;

void main() {
  testWidgets('envoyer un PDF : confirmation (nom, taille, pages), envoi, lecture dans Privio', (
    tester,
  ) async {
    final deps = await _openBob(tester);
    await _tap(tester, 'composer.attach');
    expect(find.text('5 restants'), findsOneWidget);
    expect(find.textContaining('PDF de 10 Mo au plus.'), findsOneWidget);
    await _tap(tester, 'document.pick');

    expect(find.byKey(const Key('document.confirm')), findsOneWidget);
    expect(find.text('Facture novembre.pdf'), findsOneWidget);
    expect(find.textContaining('3 pages'), findsOneWidget);
    await _tap(tester, 'document.send');

    final sent = deps.messaging.messages['conv-bob']!.last;
    expect(sent.kind, 'document');
    expect(deps.messaging.sentDocumentNames, ['Facture novembre.pdf']);
    expect(deps.documents.taken, ['/tmp/privio_test.pdf'], reason: 'fichier de travail effacé');
    // Lot 7.8 : bulle sans l'extension (déjà dite par la pastille), détails sur une ligne.
    expect(find.text('Facture novembre'), findsOneWidget);
    expect(find.text('PDF · 2 Ko'), findsOneWidget);

    // L'expéditeur garde son document : lecture sans téléchargement.
    final key = LocalCache.messageMediaKey(sent.id);
    await _tap(tester, 'document.open.$key');
    expect(find.byKey(const Key('document.viewer')), findsOneWidget);
    expect(find.byKey(const Key('document.page.0')), findsOneWidget);
    expect(find.textContaining('Page 1 sur 3'), findsOneWidget);
    // Lot 7.11 : toucher « Page 1 sur 3 » → aller à la page 3.
    await _tap(tester, 'document.goto');
    expect(find.byKey(const Key('document.goto.dialog')), findsOneWidget);
    final slider = tester.getRect(find.byKey(const Key('document.goto.slider')));
    await tester.tapAt(Offset(slider.right - 4, slider.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('Page 3 sur 3'), findsOneWidget);
    await _tap(tester, 'document.goto.ok');
    expect(find.textContaining('Page 3 sur 3'), findsOneWidget, reason: 'page atteinte');
    expect(find.byKey(const Key('document.page.2')), findsOneWidget);
    expect(deps.messaging.documentDownloads, isEmpty);
    // Ni enregistrer, ni partager, ni « ouvrir avec ».
    expect(find.byIcon(Icons.share), findsNothing);
    expect(find.byIcon(Icons.download), findsNothing);
    expect(find.byIcon(Icons.open_in_new), findsNothing);
    await _tap(tester, 'document.viewer.close');
    expect(deps.documents.released, hasLength(1), reason: 'copie de lecture effacée');
  });

  testWidgets('document reçu : « PDF · 2,4 Mo », téléchargé au toucher, puis lu', (tester) async {
    late ChatMessage m;
    final deps = await _openBob(tester, before: (d) => m = d.messaging.receiveDocument('conv-bob'));
    final key = LocalCache.messageMediaKey(m.id);
    expect(
      find.text('PDF · 2,4 Mo'),
      findsOneWidget,
      reason: 'plus de « toucher pour télécharger »',
    );
    expect(deps.messaging.documentDownloads, isEmpty, reason: 'jamais téléchargé d’office');
    await _tap(tester, 'document.download.$key');
    expect(deps.messaging.documentDownloads, [m.mediaPath]);
    await _tap(tester, 'document.open.$key');
    expect(find.byKey(const Key('document.viewer')), findsOneWidget);
    expect(deps.documents.readables, [key]);
  });

  testWidgets('lot 7.10 : document reçu téléchargé seul en Wi-Fi si activé', (tester) async {
    late ChatMessage m;
    final deps = await _openBob(
      tester,
      before: (d) {
        d.flags.mediaAuto = true;
        d.network.kind = NetKind.wifi;
        m = d.messaging.receiveDocument('conv-bob');
      },
    );
    await tester.pumpAndSettle();
    expect(deps.messaging.documentDownloads, [m.mediaPath]);
    expect(find.byKey(Key('document.open.${LocalCache.messageMediaKey(m.id)}')), findsOneWidget);
  });

  testWidgets('PDF protégé par mot de passe : refusé avant l’envoi, rien n’est décompté', (
    tester,
  ) async {
    final deps = await _openBob(tester);
    deps.documents.pagesFailure = const AppFailure(FailureCode.documentProtected);
    await _tap(tester, 'composer.attach');
    await _tap(tester, 'document.pick');
    expect(find.byKey(const Key('document.confirm')), findsNothing);
    expect(_snack(tester), contains('protégé par un mot de passe'));
    expect(deps.messaging.documentsUsed, 0);
    expect(deps.documents.taken, ['/tmp/privio_test.pdf'], reason: 'fichier de travail effacé');
  });

  testWidgets('PDF trop lourd : message clair', (tester) async {
    final deps = await _openBob(tester);
    deps.documents.pickFailure = const AppFailure(FailureCode.mediaTooLarge);
    await _tap(tester, 'composer.attach');
    await _tap(tester, 'document.pick');
    expect(_snack(tester), isNotEmpty);
    expect(deps.messaging.sentDocumentNames, isEmpty);
  });

  testWidgets('plus de documents aujourd’hui : choix désactivé', (tester) async {
    await _openBob(tester, before: (d) => d.messaging.documentsUsed = 5);
    await _tap(tester, 'composer.attach');
    expect(find.textContaining('Vous avez envoyé vos 5 documents du jour.'), findsOneWidget);
    expect(tester.widget<AttachTile>(find.byKey(const Key('document.pick'))).enabled, isFalse);
  });

  testWidgets('documents coupés dans la console : tuile grisée', (tester) async {
    await _openBob(
      tester,
      before: (d) => d.messaging.policies = const {'document_upload_enabled': false},
    );
    await _tap(tester, 'composer.attach');
    expect(tester.widget<AttachTile>(find.byKey(const Key('document.pick'))).enabled, isFalse);
    expect(find.text('Les documents ne sont pas disponibles pour le moment.'), findsOneWidget);
    expect(tester.widget<AttachTile>(find.byKey(const Key('video.gallery'))).enabled, isTrue);
  });

  test('nom, citation, console', () {
    expect(cleanDocumentName('/storage/emulated/0/Download/Facture.pdf'), 'Facture.pdf');
    expect(cleanDocumentName('Rapport\u0007 annuel'), 'Rapport annuel.pdf');
    expect(cleanDocumentName('   '), 'Document.pdf');
    expect(cleanDocumentName('${'x' * 200}.pdf').length, 120);
    expect(quoteLabel('document', 'Facture.pdf'), '📄 Facture.pdf');
    expect(kUserOverrideKeys['document_daily_limit']?.$1, 'Documents par jour');
    expect(kGroupOverrideKeys['document_upload_enabled']?.$1, 'Documents');
    expect(kUsageMetrics['messages_document'], 'Documents');
  });
}
