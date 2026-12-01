# ADR-066 — Vidéos et documents téléchargés seuls en Wi-Fi (option)

**Statut** : accepté (lot 7.10, point 2 de l'audit, validé le 01/12/2026). Complète
ADR-058 et ADR-059 (au toucher par défaut).

## Décision
- Paramètres → Stockage et données → **« Vidéos et documents »** : interrupteur
  **« Télécharger seuls en Wi-Fi »**, **désactivé par défaut**.
- Activé : une vidéo ou un document reçu se télécharge seul **en Wi-Fi seulement**
  (jamais en données mobiles), une seule tentative par fichier (échec : au toucher).
- Mode éco : toujours au toucher (interrupteur grisé).
