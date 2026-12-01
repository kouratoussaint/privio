import '../../../l10n/l10n.dart';

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/theme/privio_palette.dart';
import '../../../core/theme/privio_tokens.dart';
import '../../../data/services/document_service.dart';
import '../../../domain/models/messaging.dart';
import '../../../state/data_providers.dart';
import '../../../state/messaging_providers.dart';
import '../../../state/providers.dart';
import 'photo_widgets.dart' show kPhotoBubbleWidth, documentQuotaSheetText;

/// Lot 7.6 (ADR-059) — documents PDF dans une discussion : bulle (nom, « PDF · 2,4 Mo »,
/// téléchargement au toucher), confirmation avant envoi et lecture DANS Privio, page par
/// page. Aucun bouton enregistrer, partager, imprimer ni « ouvrir avec » ; captures
/// bloquées (FLAG_SECURE) ; le document s'efface avec son message.

/// « Il vous reste 3 documents aujourd'hui (5 par jour). »
String documentQuotaText(PhotoQuota q) => documentQuotaSheetText(q);

/// Document dans une bulle (message envoyé, reçu ou en attente d'envoi).
/// Nom affiché dans la bulle, sans l'extension .pdf déjà dite par la pastille et les détails
/// (lot 7.8). Le nom complet reste lu par le lecteur d'écran.
String documentDisplayName(String name) {
  final stem = name.replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');
  return stem.isEmpty ? name : stem;
}

class DocumentMessageContent extends ConsumerWidget {
  const DocumentMessageContent({
    super.key,
    required this.document,
    required this.name,
    required this.outgoing,
    this.sizeBytes,
    this.pendingId,
    this.onOpen,
    this.onError,
  });

  final PhotoRef document;
  final String name;
  final bool outgoing;
  final int? sizeBytes;

  /// Envoi en attente : identifiant client (avancement de l'envoi).
  final String? pendingId;

  /// Toucher un document présent sur le téléphone : lecture.
  final VoidCallback? onOpen;
  final void Function(AppFailure failure)? onError;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    final fg = outgoing ? p.onBubbleOut : p.onBubbleIn;
    final meta = outgoing ? p.bubbleOutMeta : p.bubbleInMeta;
    final here = ref.watch(mediaStoredProvider(document)).value ?? false;
    final downloading = ref.watch(mediaDownloadsProvider).contains(document.key);
    final sending = pendingId == null ? null : ref.watch(mediaUploadProgressProvider)[pendingId];
    final failedPending = pendingId == null && document.path == null;

    Future<void> download() async {
      try {
        await ref.read(mediaDownloadsProvider.notifier).download(document, kind: 'document');
      } on Object catch (e) {
        onError?.call(toAppFailure(e));
      }
    }

    final Widget trailing;
    final String hint;
    VoidCallback? onTap;
    if (failedPending) {
      trailing = Icon(Icons.refresh_rounded, color: meta);
      hint = L.t.envoi;
    } else if (pendingId != null) {
      trailing = sending == null
          ? SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: meta),
            )
          : Text(
              '${(sending * 100).round()} %',
              key: Key('document.sending.$pendingId'),
              style: theme.textTheme.labelLarge?.copyWith(color: meta),
            );
      hint = L.t.envoi;
    } else if (here) {
      trailing = Icon(Icons.chevron_right_rounded, color: meta);
      hint = L.t.lireDocument;
      onTap = onOpen;
    } else if (downloading) {
      trailing = SizedBox.square(
        dimension: 22,
        child: CircularProgressIndicator(strokeWidth: 2.5, color: meta),
      );
      hint = L.t.telechargementEnCours;
    } else {
      trailing = Icon(Icons.download_rounded, color: meta);
      hint = L.t.telecharger;
      onTap = download;
    }
    // Lot 7.8 : une ligne de détails, l'icône suffit pour télécharger.
    final details = ['PDF', if (sizeBytes != null) formatBytes(sizeBytes!)].join(' · ');
    return Semantics(
      label: [
        '${L.t.document} : $name, $details',
        if (!here && pendingId == null && !failedPending) L.t.toucherPourTelecharger,
      ].join(', '),
      button: onTap != null,
      onTapHint: hint,
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          key: Key(
            pendingId != null
                ? 'document.pending.$pendingId'
                : here
                ? 'document.open.${document.key}'
                : 'document.download.${document.key}',
          ),
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            width: kPhotoBubbleWidth,
            padding: const EdgeInsets.all(PrivioSpacing.s),
            decoration: BoxDecoration(
              color: meta.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFFD93025),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'PDF',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: PrivioSpacing.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        documentDisplayName(name),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: meta),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: PrivioSpacing.s),
                trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Confirmation avant envoi : nom, taille, nombre de pages, compteur du jour.
Future<bool> confirmDocumentSend(
  BuildContext context, {
  required String name,
  required int bytes,
  required int pages,
  PhotoQuota? quota,
}) async {
  final theme = Theme.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const Key('document.confirm'),
      title: Text(L.t.envoyerDocument),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: theme.textTheme.titleMedium),
          const SizedBox(height: PrivioSpacing.xs),
          Text(
            L.t.documentInfo(formatBytes(bytes), pages),
            key: const Key('document.confirm.info'),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: PrivioSpacing.m),
          Text(L.t.documentLuDansPrivio, style: theme.textTheme.bodySmall),
          if (quota != null) ...[
            const SizedBox(height: PrivioSpacing.xs),
            Text(documentQuotaText(quota), style: theme.textTheme.bodySmall),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(L.t.annuler)),
        FilledButton(
          key: const Key('document.send'),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(L.t.envoyer),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Lecture d'un document, page par page (pincer pour agrandir). La copie de lecture est
/// effacée en quittant l'écran.
class DocumentViewerScreen extends ConsumerStatefulWidget {
  const DocumentViewerScreen({
    super.key,
    required this.load,
    required this.readKey,
    required this.title,
    this.sentAt,
  });

  /// Octets du document (déchiffrés à l'ouverture de l'écran).
  final Future<Uint8List> Function() load;
  final String readKey;
  final String title;
  final DateTime? sentAt;

  @override
  ConsumerState<DocumentViewerScreen> createState() => _DocumentViewerScreenState();
}

class _DocumentViewerScreenState extends ConsumerState<DocumentViewerScreen> {
  late final DocumentService _service = ref.read(documentServiceProvider);
  String? _path;
  int _pages = 0;
  int _current = 0;
  String? _error;
  final Map<int, Future<Uint8List>> _rendered = {};

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      final bytes = await widget.load();
      final path = await _service.readable(widget.readKey, bytes);
      if (!mounted) {
        unawaited(_service.release(path));
        return;
      }
      _path = path;
      final pages = await _service.pageCount(path);
      if (mounted) setState(() => _pages = pages);
    } on Object catch (e) {
      if (mounted) setState(() => _error = toAppFailure(e).message);
    }
  }

  @override
  void dispose() {
    final path = _path;
    if (path != null) unawaited(_service.release(path));
    super.dispose();
  }

  Future<Uint8List> _page(int i, int width) =>
      _rendered.putIfAbsent(i, () => _service.renderPage(_path!, i, width));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    final width = (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(400, 1600);
    return Scaffold(
      key: const Key('document.viewer'),
      backgroundColor: const Color(0xFF3C3C3C),
      appBar: AppBar(
        leading: IconButton(
          key: const Key('document.viewer.close'),
          tooltip: L.t.fermer,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(color: p.onHeader),
            ),
            // Lot 7.8 : sous-titre lisible sur la barre violette.
            Text(
              [
                if (_pages > 0) L.t.pageSur(_current + 1, _pages),
                if (widget.sentAt != null)
                  DateFormat('d MMM, HH:mm', 'fr').format(widget.sentAt!.toLocal()),
              ].join(' · '),
              key: const Key('document.viewer.page'),
              style: theme.textTheme.bodySmall?.copyWith(color: p.onHeaderMuted),
            ),
          ],
        ),
      ),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(PrivioSpacing.xl),
                child: Text(
                  _error!,
                  key: const Key('document.viewer.error'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70),
                ),
              ),
            )
          : _pages == 0
          ? const Center(child: CircularProgressIndicator())
          : NotificationListener<ScrollNotification>(
              onNotification: (n) {
                final h = n.metrics.viewportDimension;
                if (h > 0) {
                  final page = (n.metrics.pixels / (h * 0.8)).floor().clamp(0, _pages - 1);
                  if (page != _current) setState(() => _current = page);
                }
                return false;
              },
              child: ListView.builder(
                key: const Key('document.pages'),
                padding: const EdgeInsets.all(PrivioSpacing.s),
                itemCount: _pages,
                itemBuilder: (_, i) => Padding(
                  padding: const EdgeInsets.only(bottom: PrivioSpacing.s),
                  child: FutureBuilder<Uint8List>(
                    future: _page(i, width),
                    builder: (_, snap) => switch (snap) {
                      AsyncSnapshot(:final Uint8List data) => InteractiveViewer(
                        maxScale: 4,
                        child: Image.memory(
                          data,
                          key: Key('document.page.$i'),
                          fit: BoxFit.fitWidth,
                          gaplessPlayback: true,
                        ),
                      ),
                      AsyncSnapshot(hasError: true) => Container(
                        height: 200,
                        color: Colors.white10,
                        alignment: Alignment.center,
                        child: Text(
                          L.t.pageIllisible,
                          style: const TextStyle(color: Colors.white70),
                        ),
                      ),
                      _ => const AspectRatio(
                        aspectRatio: 1 / 1.414,
                        child: ColoredBox(
                          color: Colors.white,
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      ),
                    },
                  ),
                ),
              ),
            ),
    );
  }
}

/// Document dans l'écran des médias et la fiche de la discussion.
class DocumentTile extends ConsumerWidget {
  const DocumentTile({super.key, required this.message, required this.title});

  final ChatMessage message;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final doc = PhotoRef.message(message);
    final here = ref.watch(mediaStoredProvider(doc)).value ?? false;
    final busy = ref.watch(mediaDownloadsProvider).contains(doc.key);
    return ListTile(
      key: Key('media.document.${message.id}'),
      leading: const Icon(Icons.picture_as_pdf_outlined, color: Color(0xFFD93025)),
      title: Text(message.body ?? L.t.document, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(DateFormat('d MMM, HH:mm', 'fr').format(message.sentAt.toLocal())),
      trailing: busy
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(here ? Icons.chevron_right : Icons.download_rounded),
      onTap: () async {
        if (!here) {
          try {
            await ref.read(mediaDownloadsProvider.notifier).download(doc, kind: 'document');
          } on Object catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(toAppFailure(e).message)));
            }
          }
          return;
        }
        if (!context.mounted) return;
        final cache = ref.read(localCacheProvider);
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => DocumentViewerScreen(
              load: () => readStoredMedia(cache, doc),
              readKey: doc.key,
              title: message.body ?? title,
              sentAt: message.sentAt,
            ),
          ),
        );
      },
    );
  }
}
