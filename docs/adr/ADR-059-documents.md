# ADR-059 — Documents PDF dans les discussions

**Statut** : accepté (lot 7.6, décisions A1, D1, E1, F1 du 30/11/2026). Suit l'ADR-058
(vidéos) et en reprend la chaîne d'envoi. Lève la réserve du dossier v1.0 pour les
documents, limités aux PDF.

## Décision
- **PDF seulement (D1)**, lus **dans Privio** : les pages sont dessinées en images par le
  lecteur PDF intégré à Android (`PdfRenderer`) ; le document n'est jamais ouvert par une
  autre application (ni script, ni lien, ni formulaire exécuté). Word, Excel et PowerPoint
  ne sont pas acceptés : il faudrait une autre application, contraire à « export interdit ».
  Aucun poids ajouté à l'APK.
- **Choix** : bouton photo → feuille « photo, vidéo ou document » → « Choisir un document
  PDF » : sélecteur de documents du système, **aucune autorisation** de lire les fichiers du
  téléphone. Le document est copié dans le dossier privé de Privio (jamais plus de la taille
  permise), lu puis effacé : il n'est ensuite gardé que chiffré.
- **Avant l'envoi** : le téléphone vérifie que le document s'ouvre (nombre de pages) ; un
  PDF **protégé par mot de passe** est refusé tout de suite, sans être décompté. Une
  confirmation montre le nom, la taille, le nombre de pages et le compteur du jour.
- **Nom** : le message porte le nom du document (1 à 120 caractères, sans caractère de
  contrôle ni chemin, terminé par « .pdf »). Pas de légende.
- **Taille et nombre (E1)** : 10 Mio au plus (`document_max_bytes`, 1 à 20 Mio),
  5 documents par compte et par jour (`document_daily_limit`, 0 à 20), groupes inclus, même
  règle que les photos et les vidéos : débité à la réservation, remboursé si le fichier est
  refusé ou l'envoi abandonné (1 h), jamais après acceptation.
- **Envoi** : fonction `document-send`, mêmes trois temps que `video-send` (réservation,
  morceaux d'1 Mio, fin) ; code commun dans `_shared/parts.ts`. Morceaux dans le même
  compartiment privé `video-parts`.
- **Contrôle serveur** : en-tête « %PDF-1.x » ou « %PDF-2.0 », marque de fin « %%EOF »
  (fichier complet), aucun chiffrement (« /Encrypt »), taille réelle.
- **Lecture** : compartiment privé `documents` (PDF uniquement), lecture par un membre tant
  que le message existe ; effacement avec le message ; copie conservée si signalé « avec
  copie ». Téléchargement **au toucher** (« PDF · 2,4 Mo »), comme les vidéos ; l'expéditeur
  garde le sien. La copie de lecture déchiffrée est effacée en quittant le lecteur.
- **Lecteur** : pages les unes sous les autres, pincer pour agrandir, « Page n sur N ».
  Aucun bouton enregistrer, partager, imprimer ni « ouvrir avec » ; captures bloquées.
- **Console (F1)** : « Documents » devient un interrupteur ordinaire, activé ; nombre et
  taille dans « Médias » ; exceptions (Pilotage) : documents par jour pour un compte,
  documents permis ou non dans un groupe.

## Limites connues
- Pas de chiffrement de bout en bout (ADR-002).
- Les informations inscrites dans le PDF (auteur, logiciel, dates) sont conservées.
- Le contrôle du serveur ne garantit pas qu'un PDF soit inoffensif pour un autre lecteur ;
  dans Privio, il n'est que dessiné en images.
- Pas de recherche dans le texte, pas de copie du texte (copie interdite, de toute façon).
- Une version de Privio antérieure au lot 7.6 n'affiche pas les documents reçus.

## Preuves
pgTAP `49_documents` (réglages dans « Médias », quota atomique et remboursé, taille
annoncée, validation réservée au service, nom contrôlé, lecture réservée, signalement,
suppression, exceptions par compte et par groupe, interrupteur) ; `scripts/ci/document_e2e.py`
(vraie fonction `document-send` et vrai Storage : morceau manquant renvoyé seul, PDF intact
chez le destinataire, refus remboursés — fichier qui n'est pas un PDF, PDF incomplet, PDF
protégé —, nom refusé, 6e document refusé, effacement par `media-purge`) ; tests Flutter
`documents_test.dart` ; module Kotlin compilé contre les bibliothèques Android.
