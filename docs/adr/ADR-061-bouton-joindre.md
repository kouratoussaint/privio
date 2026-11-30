# ADR-061 — Bouton « Joindre » (trombone)

**Statut** : accepté (lot 7.7, décisions A1, B1, C1, D1, E1 du 30/11/2026). Remplace,
dans la barre d'écriture, l'icône appareil photo du lot 3.2 et la pastille « 0 » du
lot 4.4.

## Contexte
Depuis les lots 7.5 et 7.6, l'icône appareil photo ouvrait aussi les vidéos et les
documents : elle laissait croire qu'on ne pouvait envoyer que des photos.

## Décision
- **Icône (A1)** : un trombone, « Joindre une photo, une vidéo ou un document ». Pas de
  raccourci appareil photo à côté (D1) : la barre reste dégagée sur les petits écrans.
- **Feuille « Joindre » (B1)** : grille de tuiles, trois par ligne, une couleur par type :
  Appareil photo, Photo de la galerie (photos) ; Filmer une vidéo, Vidéo de la galerie
  (vidéos) ; Document PDF. Hauteur libre : lisible sur 320 dp avec une grande police.
- **Message vocal (C1)** : reste au bouton micro (maintenir pour enregistrer), absent de
  la feuille. Les fichiers audio ne sont pas pris en charge (décision ultérieure).
- **Limites et console (E1)** : chaque tuile indique ce qui reste aujourd'hui
  (« 3 restantes ») ; elle est grisée et inactive quand la limite du jour est atteinte
  (« Demain ») ou que la console a coupé ce type (« Indisponible »). Les raisons sont
  écrites sous la grille, avec la durée maximale des vidéos et la taille maximale des
  PDF. Le trombone n'est absent que si photos, vidéos et documents sont tous coupés.
  Les compteurs sont relus à chaque ouverture de la feuille.
- GIF et autocollants restent dans le panneau emoji. Aucun changement du serveur.
