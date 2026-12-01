# ADR-063 — APK allégé : bibliothèques natives compressées

**Statut** : accepté (lot 6.5, décisions A1, B2, C2 du 01/12/2026). Complète ADR-055
(préparation du pilote) et ADR-060 (mises à jour dans l'application).

## Contexte
L'APK arm64 pesait 45 Mo (32 bits : 38 Mo), à télécharger à l'installation puis à chaque
mise à jour, souvent en données mobiles. Mesure de la version 0.1.0+106 : les trois
bibliothèques natives — moteur Flutter (11,2 Mo), code de Privio (13,1 Mo), appels
WebRTC (11,7 Mo) — étaient rangées **non compressées** (réglage par défaut d'Android,
pour les lire sans décompression). Compressées : ≈ 16 Mo au lieu de 38.

## Décision
- **A1** : `packaging.jniLibs.useLegacyPackaging = true` : bibliothèques compressées dans
  l'APK, décompressées par Android à l'installation. Attendu : arm64 ≈ 24 Mo, 32 bits
  ≈ 20 Mo à télécharger ; ≈ 17 Mo de plus occupés dans le téléphone ; installation un peu
  plus longue.
- **B2** : pas de réduction du code Android (R8) pour l'instant (≈ 1,5 Mo pour un risque
  de casser appels, vidéo ou notifications).
- **C2** : sons et polices inchangés (≈ 0,5 Mo).
- La CI refuse un APK de plus de **28 Mo (arm64)** ou **25 Mo (32 bits)** (au lieu de 45
  et 40) ; un garde-fou vérifie que le réglage reste en place.
