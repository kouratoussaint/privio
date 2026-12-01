# ADR-064 — Vidéos : choisir le passage, annuler l'envoi

**Statut** : accepté (lot 7.9, décisions C1 et D1 du 01/12/2026, issues de l'audit du
même jour). Complète ADR-058 (vidéos).

## C1 — Vidéo plus longue que la durée permise
- Après le choix d'une vidéo (galerie ; la caméra s'arrête déjà d'elle-même à la durée
  maximale), Privio lit sa durée. Si elle dépasse la durée permise (réglée dans la
  console, 60 s par défaut), l'écran **« Choisir le passage »** s'ouvre **avant** toute
  recompression : un cadre de la durée permise se fait glisser le long de la vidéo (ou se
  place en touchant la barre), « De 1:20 à 2:20 · sur 3:45 », aperçu du passage en
  boucle. Le lecteur d'écran le présente comme un curseur (± 5 s).
- « Continuer » : la recompression (Media3 Transformer) ne garde que ce passage
  (`ClippingConfiguration` début + fin) ; l'aperçu avant envoi indique « Passage de
  1:20 à 2:20 de la vidéo. ». Retour : rien n'est préparé et le fichier choisi est effacé.
- Le serveur revérifie toujours la durée (inchangé).

## D1 — Annuler un envoi en cours
- Bouton **✕** sur la bulle d'une vidéo en cours d'envoi (« 50 % ») ou en attente de
  réseau : la bulle disparaît aussitôt (« Envoi de la vidéo annulé. Elle ne compte pas
  dans votre limite du jour. »), l'envoi s'arrête avant le morceau suivant.
- Nouvelle étape **`abort`** de la fonction `video-send` : seule la réservation **en
  cours** de la personne elle-même (`video_upload_target`) est libérée par
  `release_media_reservation` (vidéo rendue au compteur du jour **immédiatement**),
  et les morceaux déjà reçus sont effacés. Sans effet (« none ») pour une autre personne,
  un envoi déjà validé ou une annulation répétée. Après annulation, plus aucun morceau ni
  aucune publication n'est accepté. Aucune migration.
- Réseau absent au moment d'annuler : la réservation expire seule après 1 h (inchangé)
  et la vidéo est alors rendue.
