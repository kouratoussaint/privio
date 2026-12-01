# ADR-062 — Retouches documents et mises à jour (audit du 1er décembre 2026)

**Statut** : accepté (lot 7.8, « Vas-y » du 01/12/2026 sur les recommandations de
l'audit des lots 6.4, 7.5, 7.6 et 7.7). Complète ADR-059 (documents) et ADR-060 (mises
à jour).

## Décisions
- **Visionneuse PDF** : titre et sous-titre (« Page 1 sur 3 · date ») lisibles sur la
  barre violette (couleurs de l'en-tête).
- **Pages** : « 1 page », « 3 pages » (pluriel) dans la confirmation d'envoi.
- **Bulle document** : nom sans l'extension « .pdf » (déjà dite par la pastille), sur
  deux lignes au plus ; détails sur une ligne (« PDF · 2,4 Mo ») ; « toucher pour
  télécharger » retiré de l'écran (l'icône suffit) mais gardé pour le lecteur d'écran.
  Le nombre de pages n'apparaît pas dans la bulle : il n'est pas transmis par le serveur.
- **Fenêtre « Nouvelle version »** : « Version du 30 novembre 2026 », numéro en petit
  (« 0.1.0 (105) ») ; seule la version la plus récente est ouverte, les autres derrière
  « Voir les versions précédentes (n) ». Même affichage pour la version obligatoire.
  Les numéros sont écrits « 0.1.0 (105) » partout côté personnes (Paramètres, À propos).
- **« Plus tard »** : mémorisé sur le téléphone (numéro de la version et moment) ; la
  fenêtre ne revient pas pour cette version avant 24 h, même après fermeture de Privio.
  Une version plus récente s'affiche tout de suite ; le bandeau la rouvre à tout moment.
- **Bandeau** : une ligne (« Nouvelle version · Mettre à jour »), phrase entière pour le
  lecteur d'écran.
- **APK effacés** : à chaque lecture du canal, les APK téléchargés d'une version déjà
  installée (ou plus ancienne) sont effacés du dossier privé `privio_update/`.

Aucun changement du serveur ni du script de publication.
