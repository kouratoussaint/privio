# ADR-065 — Mises à jour téléchargées en arrière-plan

**Statut** : accepté (lot 6.6, décisions A1 et B1 du 01/12/2026). Complète ADR-060.

## Décision
- **A1** : l'APK est téléchargé par le **gestionnaire de téléchargement d'Android**
  (`DownloadManager`) : le téléchargement continue Privio fermé, l'avancement est dans
  la notification du système, la reprise après une coupure est automatique. Fichier dans
  le dossier privé externe de Privio (`Android/data/…/files/privio_update/`, aucune
  autorisation), autorisé en données mobiles une fois la personne d'accord (avertissement
  inchangé), pas en itinérance. Un seul téléchargement retenu.
- Pendant le téléchargement, la fenêtre propose **« Continuer dans Privio »** : elle se
  ferme et le bandeau affiche « Mise à jour : 45 % » ; elle revient d'elle-même pour la
  suite (accord Android, installation, erreur).
- **B1** : téléchargement terminé Privio en arrière-plan ou fermé → notification
  **« Mise à jour de Privio prête — Touchez pour l'installer. »** (canal « Mises à jour »,
  sans contenu de message). La toucher ouvre Privio, qui **vérifie l'empreinte SHA-256**
  puis ouvre l'installateur d'Android (confirmation d'Android inchangée). Seul le
  gestionnaire de téléchargement peut signaler la fin (récepteur protégé par
  `SEND_DOWNLOAD_COMPLETED_INTENTS`).
- À l'ouverture de Privio : un téléchargement encore en cours est repris à l'écran ; un
  téléchargement terminé n'ouvre l'installateur que depuis la notification (sinon
  « Mettre à jour » l'utilise aussitôt, sans retélécharger).
- Gestionnaire indisponible (désactivé sur le téléphone) : téléchargement dans Privio
  comme au lot 6.4.
- Fichier abîmé (empreinte fausse) : effacé, message ; APK des versions installées
  effacés (lot 7.8, étendu au nouveau dossier).
