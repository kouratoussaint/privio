import '../../../l10n/l10n.dart';

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/media/photo_processing.dart';
import '../../../core/theme/privio_palette.dart';
import '../../../core/theme/privio_tokens.dart';
import '../../../domain/models/messaging.dart';
import '../../../state/data_providers.dart';
import '../../../state/messaging_providers.dart';
import 'photo_editor.dart';
import 'rich_messages.dart';

/// Largeur d'une photo dans une bulle ; la hauteur suit les proportions (bornées).
const double kPhotoBubbleWidth = 236;

double photoBubbleHeight(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) return kPhotoBubbleWidth;
  return (kPhotoBubbleWidth * height / width).clamp(140.0, 320.0);
}

/// « Il vous reste 3 photos aujourd'hui. »
String photoQuotaText(PhotoQuota q) => switch (q.remaining) {
  0 => L.t.vousAvezEnvoyeVosLimit(q.limit),
  1 => L.t.ilVousReste1Photo(q.limit),
  final n => L.t.ilVousResteNPhotos(n, q.limit),
};

/// Photo dans une bulle (message envoyé, reçu ou en attente). Toucher : plein écran.
class PhotoMessageContent extends ConsumerWidget {
  const PhotoMessageContent({
    super.key,
    required this.photo,
    required this.width,
    required this.height,
    required this.outgoing,
    this.caption,
    this.onOpen,
  });

  final PhotoRef photo;
  final int? width;
  final int? height;
  final bool outgoing;
  final String? caption;
  final void Function(Uint8List bytes)? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final p = PrivioPalette.of(context);
    final fg = outgoing ? p.onBubbleOut : p.onBubbleIn;
    final meta = outgoing ? p.bubbleOutMeta : p.bubbleInMeta;
    final h = photoBubbleHeight(width, height);
    // Économie de données : sans téléchargement automatique, une photo reçue n'est
    // téléchargée que si la personne le demande (DATA-003).
    final download =
        outgoing ||
        ref.watch(photoAutoAllowedProvider) ||
        ref.watch(photoRequestsProvider).contains(photo.key);
    final AsyncValue<Uint8List?> bytes = download
        ? ref.watch(photoBytesProvider(photo))
        : ref.watch(photoLocalProvider(photo));

    // Lot 10.3 : resté au toucher grâce au Mode éco → compté comme économisé (estimation).
    if (!outgoing &&
        bytes is AsyncData<Uint8List?> &&
        bytes.value == null &&
        ref.watch(ecoOnProvider)) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => ref
            .read(dataUsageProvider.notifier)
            .noteSkipped(photo.key, estimatePhotoBytes(width, height)),
      );
    }
    final Widget frame = switch (bytes) {
      AsyncData(value: null) => InkWell(
        key: Key('photo.download.${photo.key}'),
        onTap: () => ref.read(photoRequestsProvider.notifier).request(photo.key),
        child: _Placeholder(
          height: h,
          color: meta,
          icon: Icons.download_for_offline_outlined,
          label: L.t.photoToucherPourTelecharger,
        ),
      ),
      AsyncData(value: final Uint8List value) => GestureDetector(
        key: Key('photo.open.${photo.key}'),
        onTap: onOpen == null ? null : () => onOpen!(value),
        child: Image.memory(
          value,
          width: kPhotoBubbleWidth,
          height: h,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          cacheWidth: (kPhotoBubbleWidth * MediaQuery.devicePixelRatioOf(context)).round(),
          errorBuilder: (_, _, _) => _Placeholder(height: h, color: meta, icon: Icons.broken_image),
        ),
      ),
      AsyncError(:final error) => InkWell(
        key: Key('photo.retry.${photo.key}'),
        onTap: () => ref.invalidate(photoBytesProvider(photo)),
        child: _Placeholder(
          height: h,
          color: meta,
          icon: Icons.image_not_supported_outlined,
          label: toAppFailure(error).code == FailureCode.network
              ? L.t.horsConnexionToucherPourReessayer
              : L.t.photoIndisponible2,
        ),
      ),
      _ => _Placeholder(height: h, color: meta, loading: true),
    };

    final notDownloaded = bytes is AsyncData<Uint8List?> && bytes.value == null;
    final what = notDownloaded ? L.t.photoNonTelechargee : L.t.photo;
    return Semantics(
      label: caption == null || caption!.isEmpty ? what : '$what\u202F: $caption',
      button: onOpen != null || notDownloaded,
      onTapHint: notDownloaded ? L.t.telecharger : L.t.hintEnlarge,
      onTap: notDownloaded
          ? () => ref.read(photoRequestsProvider.notifier).request(photo.key)
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ExcludeSemantics(child: frame),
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

class _Placeholder extends StatelessWidget {
  const _Placeholder({
    required this.height,
    required this.color,
    this.icon,
    this.label,
    this.loading = false,
  });

  final double height;
  final Color color;
  final IconData? icon;
  final String? label;
  final bool loading;

  @override
  Widget build(BuildContext context) => Container(
    width: kPhotoBubbleWidth,
    height: height,
    color: color.withValues(alpha: 0.18),
    alignment: Alignment.center,
    padding: const EdgeInsets.all(PrivioSpacing.m),
    child: loading
        ? SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.5, color: color),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 32),
              if (label != null) ...[
                const SizedBox(height: 6),
                Text(
                  label!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
                ),
              ],
            ],
          ),
  );
}

/// Écran 15 — photo en plein écran (zoom). Volontairement AUCUN bouton enregistrer,
/// partager ou transférer (PHOTO-007, SEC-007) ; captures bloquées (FLAG_SECURE).
class PhotoViewerScreen extends StatelessWidget {
  const PhotoViewerScreen({
    super.key,
    required this.bytes,
    required this.title,
    this.caption,
    this.sentAt,
  });

  final Uint8List bytes;
  final String title;
  final String? caption;
  final DateTime? sentAt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      key: const Key('photo.viewer'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          key: const Key('photo.viewer.close'),
          tooltip: L.t.fermer,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleMedium?.copyWith(color: Colors.white)),
            if (sentAt != null)
              Text(
                DateFormat('d MMM, HH:mm', 'fr').format(sentAt!.toLocal()),
                style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
              ),
          ],
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: InteractiveViewer(
                maxScale: 5,
                child: Center(
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    semanticLabel: caption == null || caption!.isEmpty ? L.t.photo : caption,
                  ),
                ),
              ),
            ),
            if (caption != null && caption!.isNotEmpty)
              Container(
                width: double.infinity,
                color: Colors.black54,
                padding: const EdgeInsets.all(PrivioSpacing.l),
                child: Text(
                  caption!,
                  style: theme.textTheme.bodyLarge?.copyWith(color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Ce que la personne veut joindre depuis le trombone (lot 7.7).
enum MediaChoice { photoCamera, photoGallery, videoCamera, videoGallery, document }

/// Couleurs des tuiles, une par type (icône blanche lisible en clair comme en sombre).
const _photoColor = Color(0xFF8E44AD);
const _videoColor = Color(0xFFD81B60);
const _documentColor = Color(0xFF1E88E5);

/// Lot 7.7 : feuille « Joindre » ouverte par le trombone. Grille de tuiles (photo, vidéo,
/// document) ; chacune indique ce qui reste aujourd'hui et se grise quand la limite est
/// atteinte ou que la console a coupé ce type. Les raisons s'affichent sous la grille.
Future<MediaChoice?> showAttachSheet(
  BuildContext context, {
  bool photos = true,
  PhotoQuota? photoQuota,
  bool videos = true,
  PhotoQuota? videoQuota,
  int videoMaxSeconds = 60,
  bool documents = true,
  PhotoQuota? documentQuota,
  int documentMaxBytes = 10485760,
}) {
  bool spent(PhotoQuota? q) => q != null && q.remaining == 0;
  String status(bool on, PhotoQuota? q, {required bool feminine}) {
    if (!on) return L.t.tuileIndisponible;
    if (q == null) return '';
    return switch (q.remaining) {
      0 => L.t.tuileDemain,
      1 => feminine ? L.t.uneRestante : L.t.unRestant,
      final n => feminine ? L.t.nRestantes(n) : L.t.nRestants(n),
    };
  }

  final photoOk = photos && !spent(photoQuota);
  final videoOk = videos && !spent(videoQuota);
  final documentOk = documents && !spent(documentQuota);
  final reasons = <(Key, String)>[
    if (!photos)
      (const Key('photo.quota'), L.t.photosIndisponibles)
    else if (spent(photoQuota))
      (const Key('photo.quota'), photoQuotaText(photoQuota!)),
    if (!videos)
      (const Key('video.quota'), L.t.videosIndisponibles)
    else if (spent(videoQuota))
      (const Key('video.quota'), videoQuotaSheetText(videoQuota!)),
    if (!documents)
      (const Key('document.quota'), L.t.documentsIndisponibles)
    else if (spent(documentQuota))
      (const Key('document.quota'), documentQuotaSheetText(documentQuota!)),
  ];
  final limits = [
    if (videoOk) L.t.limiteVideos(videoMaxSeconds),
    if (documentOk) L.t.documentTailleMax(formatBytes(documentMaxBytes)),
  ].join(' ');

  return showModalBottomSheet<MediaChoice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      Widget tile(
        Key key,
        IconData icon,
        Color color,
        String label,
        String sub,
        bool enabled,
        MediaChoice choice,
      ) => AttachTile(
        key: key,
        icon: icon,
        color: color,
        label: label,
        status: sub,
        enabled: enabled,
        onTap: () => Navigator.pop(ctx, choice),
      );
      final photoSub = status(photos, photoQuota, feminine: true);
      final videoSub = status(videos, videoQuota, feminine: true);
      return SafeArea(
        child: SingleChildScrollView(
          key: const Key('attach.sheet'),
          padding: const EdgeInsets.fromLTRB(PrivioSpacing.l, 0, PrivioSpacing.l, PrivioSpacing.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: PrivioSpacing.s, bottom: PrivioSpacing.m),
                child: Text(L.t.joindreTitre, style: theme.textTheme.titleMedium),
              ),
              // Trois tuiles par ligne ; hauteur libre (grandes polices).
              LayoutBuilder(
                builder: (_, box) => Wrap(
                  spacing: PrivioSpacing.s,
                  runSpacing: PrivioSpacing.s,
                  children: [
                    for (final t in [
                      tile(
                        const Key('photo.camera'),
                        Icons.photo_camera_outlined,
                        _photoColor,
                        L.t.tuileAppareilPhoto,
                        photoSub,
                        photoOk,
                        MediaChoice.photoCamera,
                      ),
                      tile(
                        const Key('photo.gallery'),
                        Icons.photo_library_outlined,
                        _photoColor,
                        L.t.tuilePhotoGalerie,
                        photoSub,
                        photoOk,
                        MediaChoice.photoGallery,
                      ),
                      tile(
                        const Key('video.camera'),
                        Icons.videocam_outlined,
                        _videoColor,
                        L.t.tuileFilmer,
                        videoSub,
                        videoOk,
                        MediaChoice.videoCamera,
                      ),
                      tile(
                        const Key('video.gallery'),
                        Icons.video_library_outlined,
                        _videoColor,
                        L.t.tuileVideoGalerie,
                        videoSub,
                        videoOk,
                        MediaChoice.videoGallery,
                      ),
                      tile(
                        const Key('document.pick'),
                        Icons.picture_as_pdf_outlined,
                        _documentColor,
                        L.t.tuileDocumentPdf,
                        status(documents, documentQuota, feminine: false),
                        documentOk,
                        MediaChoice.document,
                      ),
                    ])
                      SizedBox(width: (box.maxWidth - 2 * PrivioSpacing.s) / 3, child: t),
                  ],
                ),
              ),
              for (final (key, text) in reasons)
                Padding(
                  padding: const EdgeInsets.only(top: PrivioSpacing.s),
                  child: Text(
                    text,
                    key: key,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
              if (limits.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: PrivioSpacing.s),
                  child: Text(
                    limits,
                    key: const Key('attach.limits'),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Tuile de la feuille « Joindre » : pastille colorée, nom, état du jour.
class AttachTile extends StatelessWidget {
  const AttachTile({
    super.key,
    required this.icon,
    required this.color,
    required this.label,
    required this.status,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String label;
  final String status;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: status.isEmpty ? label : '$label, $status',
      excludeSemantics: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.38,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.all(PrivioSpacing.xs),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: color,
                  child: Icon(icon, color: Colors.white, size: 26),
                ),
                const SizedBox(height: PrivioSpacing.xs),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (status.isNotEmpty)
                  Text(
                    status,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compteur de documents.
String documentQuotaSheetText(PhotoQuota q) => switch (q.remaining) {
  0 => L.t.vousAvezEnvoyeVosDocuments(q.limit),
  1 => L.t.ilVousReste1Document(q.limit),
  final n => L.t.ilVousResteNDocuments(n, q.limit),
};

/// Compteur de vidéos (sans le rappel de la durée).
String videoQuotaSheetText(PhotoQuota q) => switch (q.remaining) {
  0 => L.t.vousAvezEnvoyeVosVideos(q.limit),
  1 => L.t.ilVousReste1Video(q.limit),
  final n => L.t.ilVousResteNVideos(n, q.limit),
};

/// Écran 13 — aperçu avant envoi, légende facultative, compteur. Renvoie la légende
/// (éventuellement vide) si la personne envoie, null si elle renonce.
/// Sélection multiple quand le quota du jour est inconnu (hors connexion) :
/// le serveur tranchera à l'envoi.
const kMaxPhotosPerPick = 5;

/// Une photo prête à partir, avec sa légende.
class PhotoDraft {
  const PhotoDraft(this.photo, this.caption, {this.viewOnce = false});

  final PreparedPhoto photo;
  final String caption;

  /// Lot 7.3b : photo en vue unique (sans légende).
  final bool viewOnce;
}

/// Aperçu avant envoi (lot 4.5 : une ou plusieurs photos). On fait défiler les photos,
/// on peut en retirer une, chaque photo a sa légende ; chacune partira comme un message.
/// Renvoie la liste à envoyer, ou null si la personne annule.
class PhotoComposeScreen extends StatefulWidget {
  const PhotoComposeScreen({super.key, required this.photos, this.quota, this.maxCaption = 1000});

  final List<PreparedPhoto> photos;
  final PhotoQuota? quota;
  final int maxCaption;

  @override
  State<PhotoComposeScreen> createState() => _PhotoComposeScreenState();
}

class _PhotoComposeScreenState extends State<PhotoComposeScreen> {
  late final List<PreparedPhoto> _photos = [...widget.photos];
  late final List<String> _captions = List.filled(widget.photos.length, '', growable: true);
  late final List<bool> _once = List.filled(widget.photos.length, false, growable: true);
  final _caption = TextEditingController();
  final _pages = PageController();
  int _index = 0;

  @override
  void dispose() {
    _caption.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _show(int i) {
    _captions[_index] = _caption.text;
    setState(() => _index = i);
    _caption.text = _captions[i];
  }

  void _remove(int i) {
    _captions[_index] = _caption.text;
    setState(() {
      _photos.removeAt(i);
      _captions.removeAt(i);
      _once.removeAt(i);
      if (_index >= _photos.length) _index = _photos.length - 1;
    });
    _caption.text = _captions[_index];
    if (_pages.hasClients) _pages.jumpToPage(_index);
  }

  void _send() {
    _captions[_index] = _caption.text;
    Navigator.pop(context, [
      for (final (i, p) in _photos.indexed)
        PhotoDraft(p, _once[i] ? '' : _captions[i].trim(), viewOnce: _once[i]),
    ]);
  }

  String? _quotaText() {
    final q = widget.quota;
    if (q == null) return null;
    final after = q.remaining - _photos.length;
    if (after <= 0) {
      return _photos.length == 1
          ? L.t.cEstVotreDernierePhoto(q.limit)
          : L.t.ceSontVosDernieresPhotos(q.limit);
    }
    return L.t.photoQuotaAfterSend(after, q.limit);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final many = _photos.length > 1;
    final quota = _quotaText();
    return Scaffold(
      key: const Key('photo.compose'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          key: const Key('photo.compose.cancel'),
          tooltip: L.t.annuler,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
        title: Text(many ? L.t.photoIndexOf(_index + 1, _photos.length) : L.t.envoyerPhoto),
        actions: [
          // Lot 7.3a : pivoter, recadrer, dessiner.
          IconButton(
            key: const Key('photo.compose.edit'),
            tooltip: L.t.retoucherCettePhoto,
            onPressed: () async {
              final edited = await Navigator.of(context).push<PreparedPhoto>(
                MaterialPageRoute(builder: (_) => PhotoEditorScreen(photo: _photos[_index])),
              );
              if (edited != null && mounted) setState(() => _photos[_index] = edited);
            },
            icon: const Icon(Icons.tune_rounded),
          ),
          if (many)
            IconButton(
              key: const Key('photo.compose.remove'),
              tooltip: L.t.retirerCettePhoto,
              onPressed: () => _remove(_index),
              icon: const Icon(Icons.delete_outline),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PageView.builder(
                key: const Key('photo.compose.pages'),
                controller: _pages,
                itemCount: _photos.length,
                onPageChanged: _show,
                itemBuilder: (_, i) => Center(
                  child: Image.memory(
                    _photos[i].bytes,
                    fit: BoxFit.contain,
                    semanticLabel: L.t.photoIEnvoyer(i + 1),
                  ),
                ),
              ),
            ),
            if (many)
              SizedBox(
                height: 64,
                child: ListView.separated(
                  key: const Key('photo.compose.strip'),
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: PrivioSpacing.m,
                    vertical: PrivioSpacing.xs,
                  ),
                  itemCount: _photos.length,
                  separatorBuilder: (_, _) => const SizedBox(width: PrivioSpacing.s),
                  itemBuilder: (_, i) => GestureDetector(
                    key: Key('photo.compose.thumb.$i'),
                    onTap: () => _pages.animateToPage(
                      i,
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                    ),
                    child: Container(
                      width: 56,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(PrivioRadius.small),
                        border: Border.all(
                          color: i == _index ? PrivioColors.lilac : Colors.transparent,
                          width: 2,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Image.memory(_photos[i].bytes, fit: BoxFit.cover),
                    ),
                  ),
                ),
              ),
            if (quota != null)
              Padding(
                padding: const EdgeInsets.only(top: PrivioSpacing.s),
                child: Text(
                  quota,
                  key: const Key('photo.compose.quota'),
                  style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(PrivioSpacing.m),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // Lot 7.3b : vue unique (une photo en vue unique n'a pas de légende).
                  ViewOnceToggle(
                    key: const Key('photo.compose.once'),
                    value: _once[_index],
                    onChanged: (v) => setState(() => _once[_index] = v),
                    color: Colors.white,
                    activeColor: Colors.white,
                    onActiveColor: Colors.black,
                  ),
                  Expanded(
                    child: TextField(
                      key: const Key('photo.caption'),
                      enabled: !_once[_index],
                      controller: _caption,
                      minLines: 1,
                      maxLines: 4,
                      maxLength: widget.maxCaption,
                      textCapitalization: TextCapitalization.sentences,
                      style: const TextStyle(color: Colors.white),
                      cursorColor: Colors.white,
                      decoration: InputDecoration(
                        hintText: _once[_index]
                            ? L.t.vueUniqueSansLegende
                            : (many ? L.t.legendeCettePhoto : L.t.ajouterLegende),
                        hintStyle: const TextStyle(color: Colors.white60),
                        counterText: '',
                        filled: true,
                        fillColor: Colors.white12,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                      ),
                    ),
                  ),
                  const SizedBox(width: PrivioSpacing.s),
                  Badge(
                    isLabelVisible: many,
                    label: Text('${_photos.length}'),
                    backgroundColor: PrivioColors.navy,
                    child: SizedBox(
                      width: 50,
                      height: 50,
                      child: IconButton.filled(
                        key: const Key('photo.send'),
                        tooltip: many
                            ? L.t.envoyerPhotoscountPhotos(_photos.length)
                            : L.t.envoyerPhoto2,
                        style: IconButton.styleFrom(
                          backgroundColor: dark ? PrivioColors.lilac : PrivioColors.purple,
                          foregroundColor: dark ? PrivioColors.navy : Colors.white,
                        ),
                        onPressed: _send,
                        icon: const Icon(Icons.send),
                      ),
                    ),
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
