# Notes de version de Privio

Ce fichier alimente la note affichée dans l'application quand une nouvelle version est
disponible (lot 6.4, ADR-060). À chaque livraison, ajouter une entrée **en haut** :

- un titre `## …` court et compréhensible par tout le monde (il sert aussi d'identifiant :
  ne jamais renommer une entrée déjà publiée) ;
- des rubriques `### Ajouts`, `### Améliorations`, `### Corrections`, chacune avec des
  lignes `- …` écrites pour les personnes qui utilisent Privio (pas de jargon technique) ;
- facultatif : une ligne `Obligatoire : oui` sous le titre rend la version obligatoire
  (correction de sécurité, changement du serveur incompatible avec les versions
  précédentes) : les versions plus anciennes ne s'ouvrent plus que sur la mise à jour.

Chaque version verte de la CI sur `main` est publiée automatiquement si l'application a
changé ; la note reprend les entrées pas encore publiées.


## Console plus simple à utiliser
### Améliorations
- Amélioration de la console.

## Amélioration de la console
### Améliorations
- Amélioration de la console.

## Sondages lisibles
### Corrections
- Votre propre sondage est maintenant bien lisible dans votre bulle : question, choix,
  nombre de votes et barres s'affichent en blanc.

## Mises à jour, vidéos et documents plus pratiques
### Ajouts
- Les mises à jour se téléchargent en arrière-plan : vous pouvez fermer Privio, une
  notification vous prévient quand la mise à jour est prête à installer.
- Option « Télécharger seuls en Wi-Fi » pour les vidéos et documents reçus
  (Paramètres → Stockage et données).
- Documents : touchez « Page 1 sur … » pour aller directement à une page.
- Vidéos : couper le son et regarder en plein écran.
### Améliorations
- Fond plus clair entre les pages des documents en thème clair.

## Vidéos : choisir le passage, annuler l'envoi
### Ajouts
- Vidéo trop longue : faites glisser le cadre pour choisir le passage à envoyer, au lieu
  de garder seulement le début.
- Pendant l'envoi d'une vidéo, touchez ✕ pour l'annuler : elle ne compte pas dans votre
  limite du jour.

## Privio plus léger
### Améliorations
- Privio pèse environ deux fois moins à télécharger : les mises à jour consomment moins
  de données mobiles.

## Documents et mises à jour plus clairs
### Améliorations
- Les documents prennent moins de place dans la discussion et le nombre de pages est
  bien écrit (« 3 pages »).
- En lisant un document, le numéro de la page est lisible en haut de l'écran.
- La fenêtre de mise à jour indique la date de la version ; les versions précédentes
  sont repliées.
- « Plus tard » est retenu une journée, même si vous fermez Privio.
- Le fichier de mise à jour est effacé du téléphone une fois Privio mis à jour.

## Bouton « Joindre »
### Améliorations
- Le trombone remplace l'appareil photo dans la barre d'écriture : il ouvre « Joindre »
  pour envoyer une photo, une vidéo ou un document PDF.
- Chaque choix indique combien il vous en reste aujourd'hui ; s'il n'est plus possible,
  il est grisé et la raison est expliquée.
- Le message vocal ne change pas : maintenez le micro.

## Mises à jour dans l'application
### Ajouts
- Privio vérifie à chaque ouverture s'il existe une nouvelle version et vous la propose,
  avec ce qui change.
- La mise à jour se télécharge et s'installe depuis Privio : barre d'avancement, reprise
  après une coupure de réseau, avertissement si vous n'êtes pas en Wi-Fi.
- Paramètres → À propos de Privio : votre version, « Rechercher une mise à jour » et les
  nouveautés des versions précédentes.

## Documents PDF
### Ajouts
- Envoyez un document PDF (10 Mo au plus) : bouton photo → « Choisir un document PDF ».
- Les documents se lisent dans Privio, page par page, sans enregistrement ni partage ; ils
  s'effacent avec le message.
### Améliorations
- Console : le nombre et la taille des vidéos et des documents se règlent dans « Médias »,
  avec des exceptions par compte et par groupe.

## Vidéos
### Ajouts
- Envoyez une vidéo d'une minute au plus : filmez-la ou choisissez-la dans la galerie.
- La vidéo est allégée sur votre téléphone avant l'envoi pour économiser vos données.
- Chez votre correspondant, l'aperçu arrive tout de suite ; la vidéo se télécharge quand
  il la touche.
