# Sauvegarde et restauration de la base Privio

Lot 6.2 (ADR-069, décision E1). Le projet Supabase « staging » sert aussi de production.

## Ce qui est sauvegardé
Chaque nuit à 02 h 17 (heure de Ouagadougou), le workflow **« Sauvegarde quotidienne de la
base »** produit une archive **chiffrée (AES-256)**, gardée **7 jours** dans les artefacts de
GitHub Actions (onglet Actions → l'exécution → « Artifacts »).

| Dans la sauvegarde | Jamais dans la sauvegarde |
|---|---|
| Structure complète (tables, fonctions, droits, politiques, déclencheurs, tâches planifiées) | Messages, réactions, sondages, épingles, favoris |
| Comptes (connexion, profils, vérification en deux étapes, contacts, surnoms) | Photos, vocaux, vidéos, documents, GIF, autocollants (les fichiers) |
| Groupes, membres, invitations, réglages | Codes SMS, sessions et jetons de connexion |
| Console : équipe, journal, sanctions, politiques, réglages, statistiques | Signalements (ils contiennent des copies de messages), journaux techniques |

La liste exacte est `scripts/sauvegarde/tables.txt` ; la CI échoue si une table n'y est pas
classée. Après une restauration, les personnes retrouvent leur compte et leurs groupes,
sans les messages (de toute façon effacés en 72 h au plus) ; elles se reconnectent avec un
nouveau code SMS.

## À faire une fois
1. Choisir une **phrase de chiffrement** d'au moins 20 caractères et la **garder hors de
   GitHub** (gestionnaire de mots de passe, papier en lieu sûr). Sans elle, aucune
   sauvegarde ne peut être relue ; GitHub ne permet pas de la relire.
2. GitHub → dépôt → Settings → Secrets and variables → Actions → **New repository secret** :
   nom `SAUVEGARDE_CLE`, valeur : la phrase.
3. Actions → « Sauvegarde quotidienne de la base » → **Run workflow** : l'exécution doit
   être verte et produire un artefact `privio-sauvegarde-N`.

Le dépôt est public : n'importe quel compte GitHub peut télécharger l'artefact, mais il est
illisible sans la phrase. GitHub suspend les tâches planifiées d'un dépôt public sans
activité pendant 60 jours : une notification l'annonce ; relancer alors le workflow.

## Restaurer (projet Supabase NEUF)
La restauration se fait dans un **projet neuf**, jamais par-dessus la base en service.

1. Créer un projet Supabase (même région), noter son mot de passe et sa référence.
2. Télécharger l'artefact voulu (fichier `privio-sauvegarde-AAAA-MM-JJ.tar.gz.gpg`).
3. Sur un ordinateur avec `psql`, `gpg` et ce dépôt :
   ```bash
   export SAUVEGARDE_CLE='la phrase'
   scripts/sauvegarde/restaurer.sh privio-sauvegarde-AAAA-MM-JJ.tar.gz.gpg \
     "postgresql://postgres.<référence>:<mot de passe>@<hôte du pooler>:5432/postgres"
   ```
   (adresse : Supabase → projet → Connect → « Session pooler »).
   Ordre suivi : rôles, droits par défaut, structure, politiques et déclencheurs d'auth,
   storage et realtime, données, historique des migrations, tâches planifiées, puis la
   purge est relancée (exigence TTL-009).
4. Reporter sur le projet neuf la configuration qui n'est pas dans la base : Auth (Twilio,
   limites de SMS), secrets des fonctions (déploiement « Déployer les migrations » avec la
   nouvelle référence), puis reconstruire l'application avec la nouvelle adresse.

La CI rejoue cette restauration à chaque exécution (étape « Sauvegarde — restauration
complète vérifiée ») et compare la base restaurée à l'originale.
