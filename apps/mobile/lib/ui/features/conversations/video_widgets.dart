import '../../../l10n/l10n.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:video_player/video_player.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/theme/privio_palette.dart';
import '../../../core/theme/privio_tokens.dart';
import '../../../data/services/video_service.dart';
import '../../../domain/models/messaging.dart';
import '../../../state/data_providers.dart';
import '../../../state/messaging_providers.dart';
import '../../../state/providers.dart';
import 'photo_widgets.dart' show kPhotoBubbleWidth, photoBubbleHeight, videoQuotaSheetText;

/// Lot 7.5 (ADR-058) — vidéos dans une discussion : bulle (aperçu, durée, « Télécharger ·
/// 6,2 Mo »), préparation sur le téléphone, aperçu avant envoi et lecture. Comme pour les
/// photos : aucun bouton enregistrer, partager ni transférer ; captures bloquées
/// (FLAG_SECURE) ; la vidéo s'efface avec son message.

/// « 0:42 », « 1:05 ».
String formatVideoDuration(int? ms) {
  final s = ((ms ?? 0) / 1000).round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// « Il vous reste 1 vidéo aujourd'hui (2 par jour). »
String videoQuotaText(PhotoQuota q) => videoQuotaSheetText(q);

/// Vue du lecteur (remplacée dans les tests : le vrai lecteur exige le téléphone).
/// Lot 7.11 : [muted] coupe le son.
typedef VideoViewBuilder = Widget Function(File file, bool muted);
final videoViewBuilderProvider = Provider<VideoViewBuilder>(
  (ref) =>
      (file, muted) => PrivioVideoView(file: file, muted: muted),
);

/// Vidéo dans une bulle (message envoyé, reçu ou en attente d'envoi).
class VideoMessageContent extends ConsumerWidget {
  const VideoMessageContent({
    super.key,
    required this.video,
    required this.outgoing,
    this.durationMs,
    this.sizeBytes,
    this.width,
    this.height,
    this.caption,
    this.pendingId,
    this.onPlay,
    this.onError,
  });

  /// Toucher une vidéo présente sur le téléphone : lecture.

  final PhotoRef video;
  final bool outgoing;
  final int? durationMs;
  final int? sizeBytes;
  final int? width;
  final int? height;
  final String? caption;

  /// Envoi en attente : identifiant client (avancement de l'envoi).
  final String? pendingId;
  final VoidCallback? onPlay;
  final void Function(AppFailure failure)? onError;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    final fg = outgoing ? p.onBubbleOut : p.onBubbleIn;
    final meta = outgoing ? p.bubbleOutMeta : p.bubbleInMeta;
    final h = photoBubbleHeight(width, height);
    final thumb = ref.watch(videoThumbProvider(video));
    final stored = ref.watch(mediaStoredProvider(video));
    final downloading = ref.watch(mediaDownloadsProvider).contains(video.key);
    final sending = pendingId == null ? null : ref.watch(mediaUploadProgressProvider)[pendingId];
    final here = stored.value ?? false;
    // Lot 7.10 : téléchargée seule en Wi-Fi si la personne l'a choisi.
    if (pendingId == null &&
        video.path != null &&
        stored is AsyncData<bool> &&
        !here &&
        !downloading &&
        ref.watch(mediaAutoAllowedProvider)) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => ref.read(mediaDownloadsProvider.notifier).auto(video),
      );
    }

    Future<void> download() async {
      try {
        await ref.read(mediaDownloadsProvider.notifier).download(video);
      } on Object catch (e) {
        onError?.call(toAppFailure(e));
      }
    }

    final Widget picture = switch (thumb) {
      AsyncData(:final value) => Image.memory(
        value,
        width: kPhotoBubbleWidth,
        height: h,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _Backdrop(height: h, color: meta),
      ),
      _ => _Backdrop(height: h, color: meta),
    };

    // Au centre : lecture, téléchargement (avec la taille), attente ou avancement.
    final Widget center;
    final String hint;
    VoidCallback? onTap;
    if (pendingId == null && video.path == null) {
      // Envoi refusé : la bulle propose de réessayer (toucher la bulle).
      center = const _Badge(child: Icon(Icons.refresh_rounded, color: Colors.white, size: 30));
      hint = L.t.envoi;
    } else if (pendingId != null) {
      center = _Badge(
        child: sending == null
            ? const _Spinner()
            : Text(
                '${(sending * 100).round()} %',
                key: Key('video.sending.$pendingId'),
                style: theme.textTheme.labelLarge?.copyWith(color: Colors.white),
              ),
      );
      hint = L.t.envoi;
    } else if (here) {
      center = const _Badge(child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34));
      hint = L.t.lireVideo;
      onTap = onPlay;
    } else if (downloading || stored is AsyncLoading) {
      center = const _Badge(child: _Spinner());
      hint = L.t.telechargementEnCours;
    } else {
      center = _Badge(
        wide: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.download_rounded, color: Colors.white, size: 20),
            const SizedBox(width: 6),
            Text(
              sizeBytes == null ? L.t.telecharger : formatBytes(sizeBytes!),
              style: theme.textTheme.labelLarge?.copyWith(color: Colors.white),
            ),
          ],
        ),
      );
      hint = L.t.telecharger;
      onTap = download;
    }

    final label = [
      !here && pendingId == null ? L.t.videoNonTelechargee : L.t.video,
      formatVideoDuration(durationMs),
      if (sizeBytes != null && !here) formatBytes(sizeBytes!),
    ].join(', ');
    return Semantics(
      label: caption == null || caption!.isEmpty ? label : '$label : $caption',
      button: onTap != null,
      onTapHint: hint,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: GestureDetector(
              key: Key(
                pendingId != null
                    ? 'video.pending.$pendingId'
                    : here
                    ? 'video.play.${video.key}'
                    : 'video.download.${video.key}',
              ),
              onTap: onTap,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: kPhotoBubbleWidth,
                  height: h,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      picture,
                      Center(child: center),
                      Positioned(
                        left: 8,
                        bottom: 8,
                        child: _Pill(
                          icon: Icons.videocam_rounded,
                          text: formatVideoDuration(durationMs),
                        ),
                      ),
                      // Lot 7.9 (ADR-064) : annuler l'envoi ; la vidéo est rendue au compteur.
                      if (pendingId != null)
                        Positioned(
                          top: 4,
                          right: 4,
                          child: Semantics(
                            button: true,
                            label: L.t.annulerEnvoiVideo,
                            excludeSemantics: true,
                            child: IconButton(
                              key: Key('video.cancel.$pendingId'),
                              tooltip: L.t.annulerEnvoiVideo,
                              style: IconButton.styleFrom(backgroundColor: Colors.black54),
                              icon: const Icon(Icons.close_rounded, color: Colors.white),
                              onPressed: () {
                                final messenger = ScaffoldMessenger.maybeOf(context);
                                unawaited(
                                  ref.read(outboxProvider.notifier).cancelVideo(pendingId!),
                                );
                                messenger
                                  ?..hideCurrentSnackBar()
                                  ..showSnackBar(SnackBar(content: Text(L.t.envoiVideoAnnule)));
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (caption != null && caption!.isNotEmpty) ...[
            const SizedBox(height: 6),
            SizedBox(
              width: kPhotoBubbleWidth,
              child: Text(caption!, style: theme.textTheme.bodyLarge?.copyWith(color: fg)),
            ),
          ],
        ],
      ),
    );
  }
}

class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.height, required this.color});

  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: kPhotoBubbleWidth,
    height: height,
    color: Colors.black.withValues(alpha: 0.75),
    alignment: Alignment.center,
    child: Icon(Icons.movie_outlined, color: color, size: 32),
  );
}

class _Badge extends StatelessWidget {
  const _Badge({required this.child, this.wide = false});

  final Widget child;
  final bool wide;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
    padding: EdgeInsets.symmetric(horizontal: wide ? 14 : 8, vertical: 8),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(wide ? 26 : 30),
    ),
    alignment: Alignment.center,
    child: child,
  );
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 24,
    child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: Colors.white),
        const SizedBox(width: 4),
        Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.white)),
      ],
    ),
  );
}

/// Préparation (recompression) avec avancement et « Annuler ». Renvoie la vidéo prête, ou
/// null si la personne annule.
Future<PreparedVideo?> showVideoPreparation(
  BuildContext context, {
  required VideoService service,
  required String path,
  required int maxSeconds,
  required int maxBytes,
  int startMs = 0,
}) {
  return showDialog<PreparedVideo>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _PreparingDialog(
      service: service,
      path: path,
      maxSeconds: maxSeconds,
      maxBytes: maxBytes,
      startMs: startMs,
    ),
  );
}

class _PreparingDialog extends StatefulWidget {
  const _PreparingDialog({
    required this.service,
    required this.path,
    required this.maxSeconds,
    required this.maxBytes,
    this.startMs = 0,
  });

  final VideoService service;
  final String path;
  final int maxSeconds;
  final int maxBytes;
  final int startMs;

  @override
  State<_PreparingDialog> createState() => _PreparingDialogState();
}

class _PreparingDialogState extends State<_PreparingDialog> {
  double _progress = 0;
  bool _cancelled = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      final video = await widget.service.prepare(
        widget.path,
        maxSeconds: widget.maxSeconds,
        maxBytes: widget.maxBytes,
        startMs: widget.startMs,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (mounted && !_cancelled) Navigator.of(context).pop(video);
    } on Object catch (e) {
      if (!mounted || _cancelled) return;
      setState(() => _error = toAppFailure(e).message);
    }
  }

  Future<void> _cancel() async {
    _cancelled = true;
    unawaited(widget.service.cancel().catchError((Object _) {}));
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = _error;
    return AlertDialog(
      key: const Key('video.preparing'),
      title: Text(error == null ? L.t.preparationVideo : L.t.videoNonPreparee),
      content: error != null
          ? Text(error, key: const Key('video.prepare_error'))
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(L.t.preparationVideoAide, style: theme.textTheme.bodyMedium),
                const SizedBox(height: PrivioSpacing.l),
                LinearProgressIndicator(value: _progress <= 0 ? null : _progress),
                const SizedBox(height: PrivioSpacing.xs),
                Text('${(_progress * 100).round()} %', style: theme.textTheme.bodySmall),
              ],
            ),
      actions: [
        TextButton(
          key: const Key('video.prepare_cancel'),
          onPressed: error != null ? () => Navigator.of(context).pop() : _cancel,
          child: Text(error != null ? L.t.fermer : L.t.annuler),
        ),
      ],
    );
  }
}

/// Lot 7.9 : aperçu du passage choisi (remplacé dans les tests).
typedef VideoSegmentPreviewBuilder = Widget Function(File file, int startMs, int endMs);
final videoSegmentPreviewProvider = Provider<VideoSegmentPreviewBuilder>(
  (ref) =>
      (file, startMs, endMs) => _SegmentPreview(file: file, startMs: startMs, endMs: endMs),
);

/// Lot 7.9 (ADR-064) — vidéo plus longue que la durée permise : la personne fait glisser un
/// cadre de [maxSeconds] le long de la vidéo ; l'aperçu lit le passage en boucle. Renvoie
/// le début du passage (ms), ou null si la personne renonce.
class VideoSegmentScreen extends ConsumerStatefulWidget {
  const VideoSegmentScreen({
    super.key,
    required this.path,
    required this.durationMs,
    required this.maxSeconds,
  });

  final String path;
  final int durationMs;
  final int maxSeconds;

  @override
  ConsumerState<VideoSegmentScreen> createState() => _VideoSegmentScreenState();
}

class _VideoSegmentScreenState extends ConsumerState<VideoSegmentScreen> {
  /// Début affiché (suit le doigt) et début lu par l'aperçu (mis à jour au lâcher).
  int _start = 0;
  int _previewStart = 0;

  int get _window => widget.maxSeconds * 1000;
  int get _maxStart => (widget.durationMs - _window).clamp(0, widget.durationMs);

  void _move(int start, {bool commit = false}) {
    final next = start.clamp(0, _maxStart);
    setState(() {
      _start = commit ? ((next / 1000).round() * 1000).clamp(0, _maxStart) : next;
      if (commit) _previewStart = _start;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    String label(int start) {
      final from = start.clamp(0, _maxStart);
      return L.t.passageDeA(formatVideoDuration(from), formatVideoDuration(from + _window));
    }

    final range = label(_start);
    return Scaffold(
      key: const Key('video.segment'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(L.t.choisirPassage),
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Center(
                child: ref.watch(videoSegmentPreviewProvider)(
                  File(widget.path),
                  _previewStart,
                  _previewStart + _window,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                PrivioSpacing.l,
                PrivioSpacing.m,
                PrivioSpacing.l,
                0,
              ),
              child: Text(
                L.t.choisirPassageAide(widget.maxSeconds),
                style: theme.textTheme.bodyMedium?.copyWith(color: Colors.white70),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(PrivioSpacing.l),
              child: LayoutBuilder(
                builder: (_, box) {
                  final w = box.maxWidth;
                  final total = widget.durationMs <= 0 ? 1 : widget.durationMs;
                  final left = w * _start / total;
                  final width = (w * _window / total).clamp(24.0, w);
                  return Semantics(
                    slider: true,
                    label: L.t.choisirPassage,
                    value: range,
                    increasedValue: label(_start + 5000),
                    decreasedValue: label(_start - 5000),
                    onIncrease: () => _move(_start + 5000, commit: true),
                    onDecrease: () => _move(_start - 5000, commit: true),
                    child: GestureDetector(
                      key: const Key('video.segment.track'),
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (d) => _move(
                        ((d.localPosition.dx / w) * total - _window / 2).round(),
                        commit: true,
                      ),
                      onHorizontalDragUpdate: (d) =>
                          _move(_start + (d.delta.dx / w * total).round()),
                      onHorizontalDragEnd: (_) => _move(_start, commit: true),
                      child: SizedBox(
                        height: 48,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              top: 12,
                              bottom: 12,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Colors.white24,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                              ),
                            ),
                            Positioned(
                              left: left.clamp(0.0, w - width),
                              width: width,
                              top: 0,
                              bottom: 0,
                              child: DecoratedBox(
                                key: const Key('video.segment.window'),
                                decoration: BoxDecoration(
                                  color: p.accentText.withValues(alpha: 0.35),
                                  border: Border.all(color: p.accentText, width: 3),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: PrivioSpacing.l),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      range,
                      key: const Key('video.segment.range'),
                      style: theme.textTheme.titleMedium?.copyWith(color: Colors.white),
                    ),
                  ),
                  Text(
                    L.t.surDuree(formatVideoDuration(widget.durationMs)),
                    style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(PrivioSpacing.l),
              child: FilledButton(
                key: const Key('video.segment.next'),
                onPressed: () => Navigator.of(context).pop(_start),
                child: Text(L.t.continuer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lecture en boucle du passage [startMs]–[endMs] de la vidéo d'origine.
class _SegmentPreview extends StatefulWidget {
  const _SegmentPreview({required this.file, required this.startMs, required this.endMs});

  final File file;
  final int startMs;
  final int endMs;

  @override
  State<_SegmentPreview> createState() => _SegmentPreviewState();
}

class _SegmentPreviewState extends State<_SegmentPreview> {
  late final VideoPlayerController _c = VideoPlayerController.file(
    widget.file,
    videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false),
  );
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_loop);
    unawaited(
      _c
          .initialize()
          .then((_) async {
            if (!mounted) return;
            await _c.seekTo(Duration(milliseconds: widget.startMs));
            await _c.play();
            setState(() {});
          })
          .catchError((Object _) {
            if (mounted) setState(() => _failed = true);
          }),
    );
  }

  /// Fin du passage : retour à son début.
  void _loop() {
    final v = _c.value;
    if (v.isInitialized && v.isPlaying && v.position.inMilliseconds >= widget.endMs) {
      unawaited(_c.seekTo(Duration(milliseconds: widget.startMs)));
    }
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_SegmentPreview old) {
    super.didUpdateWidget(old);
    if (old.startMs != widget.startMs && _c.value.isInitialized) {
      unawaited(_c.seekTo(Duration(milliseconds: widget.startMs)).then((_) => _c.play()));
    }
  }

  @override
  void dispose() {
    _c.removeListener(_loop);
    unawaited(_c.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Text(L.t.videoIllisible, style: const TextStyle(color: Colors.white70));
    }
    final v = _c.value;
    if (!v.isInitialized) return const _Spinner();
    return GestureDetector(
      onTap: () => v.isPlaying ? _c.pause() : _c.play(),
      child: AspectRatio(
        aspectRatio: v.aspectRatio,
        child: Stack(
          alignment: Alignment.center,
          children: [
            VideoPlayer(_c),
            if (!v.isPlaying)
              const _Badge(child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34)),
          ],
        ),
      ),
    );
  }
}

/// Aperçu avant envoi : première image, durée, taille, légende facultative. Renvoie la
/// légende (éventuellement vide) si la personne envoie, null si elle renonce.
class VideoComposeScreen extends ConsumerStatefulWidget {
  const VideoComposeScreen({super.key, required this.video, this.quota});

  final PreparedVideo video;
  final PhotoQuota? quota;

  @override
  ConsumerState<VideoComposeScreen> createState() => _VideoComposeScreenState();
}

class _VideoComposeScreenState extends ConsumerState<VideoComposeScreen> {
  final _caption = TextEditingController();

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  Future<void> _preview() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoPlayerScreen(
          load: () async => widget.video.bytes,
          playKey: 'apercu',
          title: L.t.apercuVideo,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final v = widget.video;
    final quota = widget.quota;
    return Scaffold(
      key: const Key('video.compose'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(L.t.envoyerVideo),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: GestureDetector(
                  key: const Key('video.compose.preview'),
                  onTap: _preview,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Image.memory(v.thumbnail, fit: BoxFit.contain),
                      const _Badge(
                        child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: PrivioSpacing.l),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L.t.videoInfoEnvoi(
                      formatVideoDuration(v.durationMs),
                      formatBytes(v.bytes.length),
                    ),
                    key: const Key('video.compose.info'),
                    style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
                  ),
                  if (v.trimmed)
                    Padding(
                      padding: const EdgeInsets.only(top: PrivioSpacing.xs),
                      child: Text(
                        L.t.videoPassage(
                          formatVideoDuration(v.startMs),
                          formatVideoDuration(v.startMs + v.durationMs),
                        ),
                        key: const Key('video.compose.trimmed'),
                        style: theme.textTheme.bodySmall?.copyWith(color: Colors.amber.shade200),
                      ),
                    ),
                  if (quota != null)
                    Padding(
                      padding: const EdgeInsets.only(top: PrivioSpacing.xs),
                      child: Text(
                        videoQuotaText(quota),
                        style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(PrivioSpacing.m),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('video.caption'),
                      controller: _caption,
                      maxLength: 1000,
                      minLines: 1,
                      maxLines: 4,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: L.t.ajouterLegende,
                        hintStyle: const TextStyle(color: Colors.white54),
                        counterText: '',
                        filled: true,
                        fillColor: Colors.white12,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: PrivioSpacing.s),
                  IconButton.filled(
                    key: const Key('video.send'),
                    tooltip: L.t.envoyer,
                    onPressed: () => Navigator.of(context).pop(_caption.text.trim()),
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Lecture en plein écran. Volontairement AUCUN bouton enregistrer, partager ou transférer ;
/// captures bloquées (FLAG_SECURE). La copie de lecture est effacée en quittant l'écran.
class VideoPlayerScreen extends ConsumerStatefulWidget {
  const VideoPlayerScreen({
    super.key,
    required this.load,
    required this.playKey,
    required this.title,
    this.caption,
    this.sentAt,
  });

  /// Octets de la vidéo (déchiffrés à l'ouverture de l'écran).
  final Future<Uint8List> Function() load;

  /// Nom de la copie de lecture (clé du coffre).
  final String playKey;
  final String title;
  final String? caption;
  final DateTime? sentAt;

  @override
  ConsumerState<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends ConsumerState<VideoPlayerScreen> {
  late final VideoService _service = ref.read(videoServiceProvider);
  File? _file;
  String? _error;

  /// Lot 7.11 (ADR-067) : son coupé, plein écran en paysage.
  bool _muted = false;
  bool _fullScreen = false;

  Future<void> _setFullScreen(bool on) async {
    setState(() => _fullScreen = on);
    await SystemChrome.setPreferredOrientations(
      on ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : const [],
    );
    await SystemChrome.setEnabledSystemUIMode(
      on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }

  @override
  void initState() {
    super.initState();
    unawaited(
      widget
          .load()
          .then((bytes) => _service.playable(widget.playKey, bytes))
          .then((f) {
            if (mounted) {
              setState(() => _file = f);
            } else {
              unawaited(_service.release(f));
            }
          })
          .catchError((Object e) {
            if (mounted) setState(() => _error = toAppFailure(e).message);
          }),
    );
  }

  @override
  void dispose() {
    final f = _file;
    if (f != null) unawaited(_service.release(f));
    // Lot 7.11 : en quittant le plein écran, le téléphone retrouve son orientation.
    if (_fullScreen) {
      unawaited(SystemChrome.setPreferredOrientations(const []));
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final file = _file;
    final controls = [
      IconButton(
        key: const Key('video.mute'),
        tooltip: _muted ? L.t.remettreSon : L.t.couperSon,
        onPressed: () => setState(() => _muted = !_muted),
        icon: Icon(_muted ? Icons.volume_off_rounded : Icons.volume_up_rounded),
      ),
      IconButton(
        key: const Key('video.fullscreen'),
        tooltip: _fullScreen ? L.t.quitterPleinEcran : L.t.pleinEcran,
        onPressed: () => unawaited(_setFullScreen(!_fullScreen)),
        icon: Icon(_fullScreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded),
      ),
    ];
    final player = Center(
      child: _error != null
          ? Text(_error!, style: const TextStyle(color: Colors.white70))
          : file == null
          ? const _Spinner()
          : ref.watch(videoViewBuilderProvider)(file, _muted),
    );
    if (_fullScreen) {
      // Plein écran : la vidéo seule, avec ses deux boutons par-dessus.
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_setFullScreen(false));
        },
        child: Scaffold(
          key: const Key('video.viewer'),
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              Positioned.fill(child: player),
              Positioned(
                top: PrivioSpacing.s,
                right: PrivioSpacing.s,
                child: IconTheme(
                  data: const IconThemeData(color: Colors.white),
                  child: Row(children: controls),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      key: const Key('video.viewer'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        actions: controls,
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          key: const Key('video.viewer.close'),
          tooltip: L.t.fermer,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: theme.textTheme.titleMedium?.copyWith(color: Colors.white)),
            if (widget.sentAt != null)
              Text(
                DateFormat('d MMM, HH:mm', 'fr').format(widget.sentAt!.toLocal()),
                style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
              ),
          ],
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: player),
            if (widget.caption != null && widget.caption!.isNotEmpty)
              Container(
                width: double.infinity,
                color: Colors.black54,
                padding: const EdgeInsets.all(PrivioSpacing.l),
                child: Text(
                  widget.caption!,
                  style: theme.textTheme.bodyLarge?.copyWith(color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Lecteur (video_player, ExoPlayer) : lecture automatique, toucher pour mettre en pause,
/// barre d'avancement déplaçable.
class PrivioVideoView extends StatefulWidget {
  const PrivioVideoView({super.key, required this.file, this.muted = false});

  final File file;

  /// Lot 7.11 : son coupé.
  final bool muted;

  @override
  State<PrivioVideoView> createState() => _PrivioVideoViewState();
}

class _PrivioVideoViewState extends State<PrivioVideoView> {
  late final VideoPlayerController _c = VideoPlayerController.file(
    widget.file,
    videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false),
  );
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    unawaited(
      _c
          .initialize()
          .then((_) async {
            if (!mounted) return;
            if (widget.muted) await _c.setVolume(0);
            await _c.play();
          })
          .catchError((Object _) {
            if (mounted) setState(() => _failed = true);
          }),
    );
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(PrivioVideoView old) {
    super.didUpdateWidget(old);
    if (old.muted != widget.muted && _c.value.isInitialized) {
      unawaited(_c.setVolume(widget.muted ? 0 : 1));
    }
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    unawaited(_c.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Text(L.t.videoIllisible, style: const TextStyle(color: Colors.white70));
    }
    if (!_c.value.isInitialized) return const _Spinner();
    final v = _c.value;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: GestureDetector(
            key: const Key('video.toggle'),
            onTap: () => v.isPlaying ? _c.pause() : _c.play(),
            child: AspectRatio(
              aspectRatio: v.aspectRatio,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  VideoPlayer(_c),
                  if (!v.isPlaying)
                    const _Badge(
                      child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34),
                    ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(PrivioSpacing.l, PrivioSpacing.s, PrivioSpacing.l, 0),
          child: Row(
            children: [
              Text(
                formatVideoDuration(v.position.inMilliseconds),
                style: const TextStyle(color: Colors.white70),
              ),
              const SizedBox(width: PrivioSpacing.s),
              Expanded(
                child: VideoProgressIndicator(
                  _c,
                  allowScrubbing: true,
                  colors: VideoProgressColors(
                    playedColor: PrivioPalette.of(context).accentText,
                    bufferedColor: Colors.white24,
                    backgroundColor: Colors.white12,
                  ),
                ),
              ),
              const SizedBox(width: PrivioSpacing.s),
              Text(
                formatVideoDuration(v.duration.inMilliseconds),
                style: const TextStyle(color: Colors.white70),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Vignette carrée d'une vidéo (fiche de la discussion, écran des médias).
class VideoThumbTile extends ConsumerWidget {
  const VideoThumbTile({super.key, required this.message, required this.title});

  final ChatMessage message;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final video = PhotoRef.message(message);
    final thumb = ref.watch(videoThumbProvider(video));
    final here = ref.watch(mediaStoredProvider(video)).value ?? false;
    return ClipRRect(
      borderRadius: BorderRadius.circular(PrivioRadius.small),
      child: InkWell(
        key: Key('fiche.media.video.${message.id}'),
        onTap: () async {
          if (!here) {
            try {
              await ref.read(mediaDownloadsProvider.notifier).download(video);
            } on Object catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(toAppFailure(e).message)));
              }
            }
            return;
          }
          if (!context.mounted) return;
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => VideoPlayerScreen(
                load: () => readStoredMedia(ref.read(localCacheProvider), video),
                playKey: video.key,
                title: title,
                sentAt: message.sentAt,
              ),
            ),
          );
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            switch (thumb) {
              AsyncData(:final value) => Image.memory(value, fit: BoxFit.cover),
              _ => ColoredBox(color: theme.colorScheme.surfaceContainerHighest),
            },
            Center(
              child: Icon(
                here ? Icons.play_circle_fill_rounded : Icons.download_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
            Positioned(
              left: 4,
              bottom: 4,
              child: _Pill(
                icon: Icons.videocam_rounded,
                text: formatVideoDuration(message.durationMs),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
