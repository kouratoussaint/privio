# ADR-058 — Vidéos dans les discussions

**Statut** : accepté (lot 7.5, décisions A1, B1, C1, E1, F1 et G du 30/11/2026). Le lot
7.6 (documents PDF, décision D1) suivra. Lève la réserve du dossier v1.0 (« médias vidéo
désactivés au MVP, activation future via release ») pour les vidéos.

## Décision
- **Durée et poids (B1)** : 60 s au plus (`video_max_seconds`, réglable 10 à 180 s). La
  vidéo choisie est **recompressée sur le téléphone** : petit côté ramené à 480 px (jamais
  agrandi), H.264 + AAC, environ 1 Mbit/s, soit **5 à 8 Mo par minute** ; plus longue que
  la durée permise, seul le début part et la personne en est prévenue avant l'envoi.
  16 Mio au plus après compression (`video_max_bytes`, réglable dans « Avancé ») ; au-delà,
  le téléphone recommence plus léger (360 px, puis débit réduit).
- **Choix** : bouton photo → feuille « photo ou vidéo » ; filmer (l'appareil s'arrête à la
  durée permise) ou choisir dans la galerie, par le sélecteur du système : **aucune
  autorisation** demandée, rien n'est enregistré dans la galerie par Privio.
- **Compression (G)** : écrite en Kotlin avec **Media3 Transformer** (Google), même version
  que le lecteur (1.9.2) ; les paquets Flutter de compression ne sont plus maintenus. HDR
  ramené en SDR (Android 10 et plus). Aperçu : première image en JPEG (480 px).
- **Envoi** : fonction `video-send` en trois temps — réservation (taille annoncée contrôlée,
  quota débité dans la même transaction), **morceaux d'1 Mio** (un morceau perdu se renvoie
  seul ; requêtes courtes sur un réseau lent), fin. Les morceaux vont dans le compartiment
  privé `video-parts`, illisible par les téléphones.
- **Contrôle serveur (G)** : le fichier réassemblé doit être un MP4 **H.264 + AAC** (une
  piste image, au plus une piste son, rien d'autre, pas de fragments) ; la durée réelle est
  la plus longue des en-têtes et des tables d'échantillons (des en-têtes qui « mentent » ne
  suffisent pas) ; dimensions et taille vérifiées. Le fichier est **réécrit sans
  métadonnées** (position GPS, appareil, titre, dates de création), le film en tête ; les
  positions des échantillons sont recalculées (images décodées identiques à l'original,
  vérifié). L'aperçu est nettoyé comme une photo.
- **Quota (E1)** : `video_daily_limit` (2), séparé des photos, groupes inclus, même règle :
  débité à la réservation, remboursé si le fichier est refusé ou l'envoi abandonné
  (1 h), jamais après acceptation.
- **Lecture** : compartiment privé `videos` (vidéo et aperçu « `<chemin>.jpg` »), lecture
  par un membre tant que le message existe, comme une photo ; ni URL publique ni signée.
  La vidéo et son aperçu s'effacent avec le message (purge des morceaux restés en place).
  Console : une vidéo signalée « avec copie » est conservée pour la modération.
- **Téléchargement (C1)** : l'aperçu arrive tout de suite (quelques Ko) ; la vidéo se
  télécharge **au toucher** (« Télécharger · 6,2 Mo », taille donnée par `get_messages`),
  puis reste chiffrée sur le téléphone jusqu'à l'expiration. L'expéditeur garde la sienne.
- **Lecteur** : `video_player` (officiel, ExoPlayer). Pour la lecture, la vidéo est
  déchiffrée dans un fichier temporaire du dossier privé de Privio, effacé en quittant le
  lecteur (et au démarrage suivant s'il en reste). Aucun bouton enregistrer, partager ni
  transférer ; captures bloquées (FLAG_SECURE).
- **Activation (F1)** : « Vidéos » devient un interrupteur ordinaire de la console
  (Fonctionnalités), **activé**. Coupé : plus d'envoi, les vidéos envoyées restent
  visibles. Photos coupées et vidéos permises : seules les vidéos sont proposées.

## Limites connues
- Pas de chiffrement de bout en bout (ADR-002) : le serveur voit la vidéo.
- Une vidéo affichée peut être filmée avec un autre appareil.
- Selon le téléphone, l'application appareil photo peut garder sa propre copie de la vidéo
  filmée (comportement du fabricant, comme pour les photos).
- Pas de vue unique pour les vidéos, pas de découpe choisie (seul le début part).
- Le téléchargement n'affiche pas d'avancement (attente indiquée) ; l'envoi, si.
- Stockage : les vidéos pèsent lourd (100 personnes × 2 vidéos de 8 Mo par jour ≈ 5 Go au
  plus, effacés en 72 h au plus) ; à rapprocher de la décision budget du lot 6.2.
- Une version de Privio antérieure au lot 7.5 n'affiche pas les vidéos reçues.

## Preuves
pgTAP `48_videos` (réglages, quota atomique et remboursé, taille annoncée, validation
réservée au service, lecture réservée, signalement, statistiques, suppression, réservation
abandonnée, interrupteur) ; `scripts/ci/video_e2e.py` (vraie fonction `video-send` et vrai
Storage : morceau manquant renvoyé seul, position GPS et titre retirés, aperçu nettoyé,
lecture refusée aux tiers et sans jeton, refus remboursés, 3e vidéo refusée, morceaux et
fichiers effacés par `media-purge`) ; module `_shared/mp4video.ts` vérifié sur des vidéos
ffmpeg (images décodées identiques, HEVC, MP4 fragmenté, fichier tronqué et son seul
refusés) ; tests Flutter `videos_test.dart` ; module Kotlin compilé contre Media3 1.9.2.

## Complément du 30/11/2026 (7.5-bis, réglages de la console)
« Taille maximale d'une vidéo » quitte « Avancé » pour « Médias », à côté du nombre de
vidéos par jour et de la durée ; les tailles de plusieurs Mo se règlent par pas d'1 Mo.
Exceptions (Pilotage) : vidéos par jour pour un compte, vidéos permises ou non dans un
groupe (le serveur applique l'exception du compte au quota et celle du groupe à l'envoi).

