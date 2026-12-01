import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privio/app.dart';
import 'package:privio/core/errors/app_failure.dart';
import 'package:privio/data/services/device_services.dart' show NetKind;
import 'package:privio/data/services/photo_picker.dart';
import 'package:privio/data/storage/local_cache.dart';
import 'package:privio/data/storage/local_store.dart';
import 'package:privio/domain/models/account.dart';
import 'package:privio/domain/models/console.dart';
import 'package:privio/domain/models/console_team.dart';
import 'package:privio/domain/models/messaging.dart';
import 'package:privio/ui/features/conversations/chat_screen.dart' show quoteLabel;
import 'package:privio/ui/features/conversations/photo_widgets.dart' show AttachTile;
import 'package:privio/ui/features/conversations/video_widgets.dart';

import '../helpers/fakes.dart';

/// Lot 7.5 (ADR-058) — vidéos : choisir, préparer (avancement, annulation), aperçu avec
/// légende, envoi (avancement), lecture ; vidéo reçue téléchargée au toucher (« 6,2 Mo ») ;
/// compteur du jour ; interrupteur de la console.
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

/// Bouton photo → « Choisir une vidéo » → préparation → aperçu.
Future<void> _chooseVideo(WidgetTester tester) async {
  await _tap(tester, 'composer.attach');
  await _tap(tester, 'video.gallery');
}

String _snack(WidgetTester tester) => tester
    .widget<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)))
    .data!;

void main() {
  testWidgets('envoyer une vidéo : préparation, aperçu, légende, avancement, puis lecture', (
    tester,
  ) async {
    final deps = await _openBob(tester);
    final hold = deps.messaging.holdVideo = Completer<void>();
    await _tap(tester, 'composer.attach');
    expect(find.text('2 restantes'), findsNWidgets(2));
    expect(find.textContaining('Vidéos de 60\u00A0s au plus.'), findsOneWidget);
    await _tap(tester, 'video.gallery');
    expect(deps.videos.sources, [PhotoSource.gallery]);
    expect(deps.videos.maxSeconds, [60], reason: 'durée maximale réglée dans la console');

    expect(find.byKey(const Key('video.compose')), findsOneWidget);
    expect(find.textContaining('0:42 · 6'), findsOneWidget);
    expect(find.textContaining('Ko après allègement'), findsOneWidget);
    expect(find.byKey(const Key('video.compose.trimmed')), findsNothing);
    await tester.enterText(find.byKey(const Key('video.caption')), '  La fête  ');
    await tester.tap(find.byKey(const Key('video.send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Envoi retenu à mi-chemin : la bulle en attente montre l'avancement.
    final pending = deps.messaging.sentVideoIds.single;
    expect(find.byKey(Key('video.sending.$pending')), findsOneWidget);
    expect(find.text('50 %'), findsOneWidget);

    hold.complete();
    await tester.pumpAndSettle();
    final sent = deps.messaging.messages['conv-bob']!.last;
    expect(sent.kind, 'video');
    expect(deps.messaging.sentCaptions.last, 'La fête');
    expect(find.text('La fête'), findsOneWidget);
    expect(deps.messaging.videosUsed, 1);

    // L'expéditeur garde sa vidéo (chiffrée) : lecture sans téléchargement.
    expect(deps.vault.files.containsKey(LocalCache.messageMediaKey(sent.id)), isTrue);
    expect(
      deps.vault.files.containsKey(LocalCache.thumbKey(LocalCache.messageMediaKey(sent.id))),
      isTrue,
      reason: 'aperçu gardé à côté',
    );
    await _tap(tester, 'video.play.msg-${sent.id}');
    expect(find.byKey(const Key('video.viewer')), findsOneWidget);
    expect(find.byKey(const Key('video.player.fake')), findsOneWidget);
    expect(deps.messaging.videoDownloads, isEmpty);
    // Aucun bouton enregistrer, partager ni transférer.
    expect(find.byIcon(Icons.download), findsNothing);
    expect(find.byIcon(Icons.share), findsNothing);
    await _tap(tester, 'video.viewer.close');
    expect(deps.videos.released, hasLength(1), reason: 'copie de lecture effacée');
  });

  testWidgets('vidéo reçue : aperçu, « Télécharger · 6,2 Mo », puis lecture', (tester) async {
    late ChatMessage m;
    final deps = await _openBob(
      tester,
      before: (d) => m = d.messaging.receiveVideo('conv-bob', caption: 'Au marché'),
    );
    final key = LocalCache.messageMediaKey(m.id);
    expect(find.byKey(Key('video.download.$key')), findsOneWidget);
    expect(find.text('6,2 Mo'), findsOneWidget);
    expect(find.text('0:42'), findsOneWidget);
    expect(find.text('Au marché'), findsOneWidget);
    expect(deps.messaging.videoDownloads, isEmpty, reason: 'jamais téléchargée d’office');

    await _tap(tester, 'video.download.$key');
    expect(deps.messaging.videoDownloads, [m.mediaPath]);
    expect(find.byKey(Key('video.play.$key')), findsOneWidget);
    await _tap(tester, 'video.play.$key');
    expect(find.byKey(const Key('video.player.fake')), findsOneWidget);
    expect(deps.videos.played, [key]);

    // Lot 7.11 : couper le son, plein écran en paysage (le retour quitte le plein écran).
    final system = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      system.add(call);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _tap(tester, 'video.mute');
    expect(find.textContaining('muet'), findsOneWidget);
    await _tap(tester, 'video.fullscreen');
    expect(find.byKey(const Key('video.viewer.close')), findsNothing, reason: 'vidéo seule');
    final orientations = system.where((c) => c.method == 'SystemChrome.setPreferredOrientations');
    expect(orientations.last.arguments, [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('video.viewer')),
      findsOneWidget,
      reason: 'retour : plein écran quitté',
    );
    expect(find.byKey(const Key('video.viewer.close')), findsOneWidget);
    expect(
      system.where((c) => c.method == 'SystemChrome.setPreferredOrientations').last.arguments,
      isEmpty,
    );
    expect(find.textContaining('muet'), findsOneWidget, reason: 'son toujours coupé');
  });

  testWidgets('lot 7.9 : vidéo trop longue : la personne choisit le passage de 60 s', (
    tester,
  ) async {
    final deps = await _openBob(tester);
    deps.videos.sourceMs = 225000; // 3:45
    await _chooseVideo(tester);
    expect(find.byKey(const Key('video.segment')), findsOneWidget);
    expect(find.text('De 0:00 à 1:00'), findsOneWidget);
    expect(find.text('sur 3:45'), findsOneWidget);
    expect(find.text('passage 0-60000'), findsOneWidget, reason: 'aperçu du passage');
    expect(deps.videos.starts, isEmpty, reason: 'rien n’est préparé avant le choix');

    // Toucher la barre : le cadre se centre là (110 s → passage 1:20–2:20).
    final track = tester.getRect(find.byKey(const Key('video.segment.track')));
    await tester.tapAt(Offset(track.left + track.width * 110 / 225, track.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('De 1:20 à 2:20'), findsOneWidget);
    expect(find.text('passage 80000-140000'), findsOneWidget);

    // Glisser le cadre vers la fin : il s'arrête au bout de la vidéo.
    await tester.drag(find.byKey(const Key('video.segment.window')), Offset(track.width, 0));
    await tester.pumpAndSettle();
    expect(find.text('De 2:45 à 3:45'), findsOneWidget);

    await _tap(tester, 'video.segment.next');
    expect(deps.videos.starts, [165000]);
    expect(find.byKey(const Key('video.compose')), findsOneWidget);
    expect(find.text('Passage de 2:45 à 3:45 de la vidéo.'), findsOneWidget);
  });

  testWidgets('lot 7.9 : annuler l’envoi en cours : bulle retirée, vidéo rendue', (tester) async {
    final deps = await _openBob(tester);
    final hold = deps.messaging.holdVideo = Completer<void>();
    await _chooseVideo(tester);
    await tester.tap(find.byKey(const Key('video.send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final pending = deps.messaging.sentVideoIds.single;
    expect(find.byKey(Key('video.sending.$pending')), findsOneWidget);
    expect(deps.messaging.videosUsed, 1, reason: 'décomptée pendant l’envoi');

    await tester.tap(find.byKey(Key('video.cancel.$pending')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(Key('pending.$pending')), findsNothing, reason: 'bulle retirée aussitôt');
    expect(find.textContaining('Envoi de la vidéo annulé'), findsWidgets);
    expect(deps.messaging.abortedVideos, contains(pending));
    expect(deps.messaging.videosUsed, 0, reason: 'rendue au compteur tout de suite');

    // L'envoi retenu reprend : il s'arrête au morceau suivant, rien n'est publié.
    hold.complete();
    await tester.pumpAndSettle();
    expect(deps.messaging.messages['conv-bob']!.where((m) => m.kind == 'video'), isEmpty);
    expect(find.byKey(Key('pending.$pending')), findsNothing);
    expect(find.textContaining('Non envoyé'), findsNothing, reason: 'pas d’échec affiché');
    expect(deps.messaging.videosUsed, 0);
  });

  testWidgets('lot 7.10 : « Télécharger seuls en Wi-Fi » : vidéo reçue téléchargée seule', (
    tester,
  ) async {
    late ChatMessage m;
    // Réglage activé mais données mobiles : rien d'office.
    var deps = await _openBob(
      tester,
      before: (d) {
        d.flags.mediaAuto = true;
        m = d.messaging.receiveVideo('conv-bob');
      },
    );
    expect(deps.messaging.videoDownloads, isEmpty, reason: 'jamais en données mobiles');

    await tester.pumpWidget(const SizedBox());
    deps = await _openBob(
      tester,
      before: (d) {
        d.flags.mediaAuto = true;
        d.network.kind = NetKind.wifi;
        m = d.messaging.receiveVideo('conv-bob');
      },
    );
    await tester.pumpAndSettle();
    expect(deps.messaging.videoDownloads, [m.mediaPath], reason: 'Wi-Fi : téléchargée seule');
    expect(find.byKey(Key('video.play.${LocalCache.messageMediaKey(m.id)}')), findsOneWidget);
  });

  testWidgets('lot 7.9 : renoncer au choix du passage : rien n’est préparé', (tester) async {
    final deps = await _openBob(tester);
    deps.videos.sourceMs = 90000;
    await _chooseVideo(tester);
    expect(find.byKey(const Key('video.segment')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('video.segment')), findsNothing);
    expect(deps.videos.starts, isEmpty);
    expect(deps.videos.discarded, ['/tmp/privio_test_video.mp4'], reason: 'fichier effacé');
  });

  testWidgets('lot 7.9 : vidéo courte : pas de choix du passage', (tester) async {
    final deps = await _openBob(tester);
    await _chooseVideo(tester);
    expect(find.byKey(const Key('video.segment')), findsNothing);
    expect(find.byKey(const Key('video.compose')), findsOneWidget);
    expect(deps.videos.starts, [0]);
  });

  testWidgets('préparation annulée : rien n’est envoyé', (tester) async {
    final deps = await _openBob(tester);
    deps.videos.hold = Completer<void>();
    await _tap(tester, 'composer.attach');
    await tester.tap(find.byKey(const Key('video.camera')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('video.preparing')), findsOneWidget);
    expect(find.text('40 %'), findsOneWidget);
    await _tap(tester, 'video.prepare_cancel');
    expect(deps.videos.cancelled, 1);
    deps.videos.hold!.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('video.compose')), findsNothing);
    expect(deps.messaging.sentVideoIds, isEmpty);
  });

  testWidgets('vidéo illisible : message clair, rien n’est envoyé', (tester) async {
    final deps = await _openBob(tester);
    deps.videos.prepareFailure = const AppFailure(FailureCode.videoUnreadable);
    await _chooseVideo(tester);
    expect(find.byKey(const Key('video.prepare_error')), findsOneWidget);
    expect(find.textContaining('ne peut pas être lue ou préparée'), findsOneWidget);
    await _tap(tester, 'video.prepare_cancel');
    expect(deps.messaging.sentVideoIds, isEmpty);
  });

  testWidgets('plus de vidéos aujourd’hui : choix désactivés ; refus du serveur expliqué', (
    tester,
  ) async {
    final deps = await _openBob(tester, before: (d) => d.messaging.videosUsed = 2);
    await _tap(tester, 'composer.attach');
    expect(find.textContaining('Vous avez envoyé vos 2 vidéos du jour.'), findsOneWidget);
    expect(tester.widget<AttachTile>(find.byKey(const Key('video.gallery'))).enabled, isFalse);
    expect(tester.widget<AttachTile>(find.byKey(const Key('video.camera'))).enabled, isFalse);
    expect(
      tester.widget<AttachTile>(find.byKey(const Key('photo.gallery'))).enabled,
      isTrue,
      reason: 'les photos ont leur propre compteur',
    );

    // Compteur dépassé entre-temps (autre téléphone) : le serveur refuse, la vidéo reste
    // « Non envoyé ».
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    deps.messaging.videosUsed = 0;
    await _chooseVideo(tester);
    deps.messaging.videosUsed = 2;
    await tester.tap(find.byKey(const Key('video.send')));
    await tester.pumpAndSettle();
    expect(_snack(tester), contains('toutes vos vidéos du jour'));
  });

  testWidgets('vidéos coupées dans la console : tuiles grisées, raison affichée', (tester) async {
    final deps = await _openBob(
      tester,
      before: (d) => d.messaging.policies = const {'video_upload_enabled': false},
    );
    await _tap(tester, 'composer.attach');
    expect(tester.widget<AttachTile>(find.byKey(const Key('photo.gallery'))).enabled, isTrue);
    expect(tester.widget<AttachTile>(find.byKey(const Key('video.gallery'))).enabled, isFalse);
    expect(find.text('Les vidéos ne sont pas disponibles pour le moment.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('video.gallery')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('attach.sheet')), findsOneWidget, reason: 'tuile grisée');
    expect(deps.videos.sources, isEmpty);
  });

  test('modèle : taille, type, citation et durée', () {
    final now = DateTime.utc(2026, 11, 30, 12);
    final m = ChatMessage.fromJson({
      'id': 'v1',
      'kind': 'video',
      'sender_id': 'u2',
      'body': 'La fête',
      'sent_at': now.toIso8601String(),
      'expires_at': now.add(const Duration(hours: 1)).toIso8601String(),
      'updated_at': now.toIso8601String(),
      'media_path': 'c/v.mp4',
      'media_duration_ms': 42000,
      'media_width': 480,
      'media_height': 854,
      'media_bytes': 6500000,
    });
    expect(m.isVideo && m.hasViewableVideo, isTrue);
    expect(m.bytes, 6500000);
    expect(ChatMessage.fromJson(m.toJson()).bytes, 6500000, reason: 'gardé dans le cache');
    expect(quoteLabel('video', 'La fête'), '🎬 La fête');
    expect(quoteLabel('video', null), '🎬 Vidéo');
    expect(formatVideoDuration(42000), '0:42');
    expect(formatVideoDuration(65400), '1:05');
  });

  test('console (7.5-bis) : taille par pas d’1 Mo, exceptions par compte et par groupe', () {
    const size = ConsolePolicy(
      key: 'video_max_bytes',
      category: 'media',
      label: 'Taille maximale d’une vidéo',
      unit: 'o',
      valueType: 'integer',
      value: 16777216,
      defaultValue: 16777216,
      min: 1048576,
      max: 33554432,
    );
    String plain(String t) => t.replaceAll(RegExp(r'\s'), ' ');
    expect(plain(size.format(size.value)), '16 Mo');
    expect(size.step, 1048576);
    expect(plain(size.format(16777216 + size.step)), '17 Mo');
    expect(kUserOverrideKeys['video_daily_limit']?.$1, 'Vidéos par jour');
    expect(kGroupOverrideKeys['video_upload_enabled']?.$1, 'Vidéos');
  });

  test('cache : la vidéo et son aperçu disparaissent avec le message', () async {
    final cache = LocalCache(MemoryLocalStore());
    final now = DateTime.now();
    final m = ChatMessage(
      id: 'v1',
      kind: 'video',
      senderId: 'u2',
      sentAt: now,
      expiresAt: now.add(const Duration(hours: 1)),
      updatedAt: now,
      mediaPath: 'c/v.mp4',
      durationMs: 1000,
      width: 2,
      height: 2,
    );
    await cache.putMessages('c', [m]);
    final key = LocalCache.messageMediaKey('v1');
    await cache.putMedia(key, [1, 2, 3], m.expiresAt);
    await cache.putMedia(LocalCache.thumbKey(key), [4], m.expiresAt);
    await cache.putMessages('c', [
      ChatMessage(
        id: 'v1',
        kind: 'video',
        senderId: 'u2',
        sentAt: now,
        expiresAt: m.expiresAt,
        updatedAt: now,
        deletedAt: now,
      ),
    ]);
    expect(cache.mediaKeys, isEmpty, reason: 'supprimée pour tous : rien ne reste');
  });
}
