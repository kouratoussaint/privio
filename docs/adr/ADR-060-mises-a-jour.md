# ADR-060 — Mises à jour dans l'application

**Statut** : accepté (lot 6.4, décisions A3, B2, C1, D1, E1, F, G1 du 30/11/2026).

## Contexte
Pendant le pilote, Privio est distribué en APK hors Play Store. Sans canal de mise à jour,
chaque nouvelle version doit être envoyée à la main et les personnes restent sur des
versions anciennes. La console savait déjà exiger une version minimale (`app_min_build`)
mais sans moyen de l'obtenir depuis l'application.

## Décision
- **Canal (A3)** : les « Releases » GitHub du dépôt public. Un manifeste
  `version.json` est attaché à la release fixe `canal-staging` ; l'application le lit à
  l'adresse `https://github.com/<dépôt>/releases/download/canal-staging/version.json`
  (servie par le réseau de diffusion de GitHub, sans limite d'appels ni clé). L'adresse
  est fixée à la compilation (`--dart-define=UPDATE_MANIFEST_URL`) ; vide → pas de canal.
  Aucun secret dans l'application.
- **Publication (B2)** : chaque CI verte sur `main` publie automatiquement (travail
  « Publication ») une release `staging-0.1.0-N` (préversion) avec les deux APK, **si**
  `apps/mobile` ou `docs/NOTES_DE_VERSION.md` a changé depuis la dernière publication et
  si le numéro est plus récent. Script `scripts/publication/publier.py` (essai à blanc :
  `--essai`), testé par `test_publier.py` dans les garde-fous.
- **Numéro de version (F)** : `--build-name=0.1.0 --build-number=<numéro de la CI>` ;
  versionCode Android croissant (×1000 par processeur avec `--split-per-abi`). Les APK sont
  signés par la clé stable de la CI : une mise à jour s'installe par-dessus sans perdre
  les données.
- **Manifeste** : `min_build`, dernière version (nom, numéro, date, commit, APK arm64 et
  32 bits avec adresse, SHA-256 et taille, notes), historique des 20 dernières, titres de
  notes déjà publiés.
- **Notes de version** : `docs/NOTES_DE_VERSION.md`, entrées `## titre` avec
  `### Ajouts / Améliorations / Corrections`, écrites pour les personnes qui utilisent
  Privio. Une version reprend les entrées pas encore publiées.
- **Vérification (C1)** : à chaque ouverture et au retour après 30 min en arrière-plan.
  Si une version plus récente existe : fenêtre « Nouvelle version » (version, notes de
  toutes les versions manquées, taille, « Mettre à jour », « Plus tard ») ; après
  « Plus tard », le bandeau existant reste et la rouvre. Paramètres → « À propos de
  Privio » : version installée, état, « Rechercher une mise à jour », « Nouveautés ».
- **Obligatoire (D1)** : une ligne `Obligatoire : oui` sous le titre d'une note fixe
  `min_build` au numéro publié. L'application exige le plus grand de `min_build` (canal)
  et `app_min_build` (console) : seul l'écran de mise à jour s'affiche, avec la note.
- **Téléchargement et installation (E1)** : APK choisi selon le processeur
  (`Build.SUPPORTED_ABIS`), barre d'avancement, reprise après coupure (en-tête `Range`,
  fichier `.part`), avertissement hors Wi-Fi (« Télécharger quand même »), **empreinte
  SHA-256 vérifiée** avant l'installation (fichier abîmé → effacé, message), puis
  installateur d'Android par `FileProvider` (dossier privé `privio_update/`). Autorisation
  `REQUEST_INSTALL_PACKAGES` ; la première fois, Android demande « Installer des applis
  inconnues » : Privio explique et ouvre le réglage, puis reprend au retour. Android
  affiche toujours sa propre confirmation : rien ne s'installe sans l'accord de la
  personne.
- **Console (G1)** : « Santé du service » montre la dernière version publiée à côté de la
  répartition des versions installées et du réglage de la version minimale.

## Conséquences
- La première version contenant le canal s'installe à la main ; les suivantes viennent de
  l'application.
- Le dépôt doit rester public (sinon les adresses des APK ne sont plus lisibles sans
  jeton).
- Production (lot 6.2) : un canal `production` distinct pourra être ajouté par le même
  script.
