# ADR-069 — Production, SMS, sauvegardes et canal de production

**Statut** : accepté (lot 6.2, décisions A à F du 02/12/2026).

## A — Projet de production
Le projet Supabase « staging » sert aussi de production (fournisseur SMS Twilio déjà
configuré par le propriétaire). Pas de second projet.

## B2 — Données de test
Les comptes et groupes de test sont gardés ; les testeurs continuent avec leur compte.

## C2 — Pays autorisés
Inscription ouverte à tous les pays (pas de restriction au +226).

## D1 — Coût des SMS
Pas de code nouveau : la limite « SMS envoyés par heure » de Supabase (Authentication →
Rate Limits) est réglée par le propriétaire, et l'alerte « pic de codes SMS » de la console
(lot 5.7) le prévient. Les autorisations géographiques de Twilio restent à sa main.

## E1 — Sauvegardes
- Workflow « Sauvegarde quotidienne de la base » (02 h 17 UTC) : `supabase db dump` du
  projet lié, archive **chiffrée AES-256** (phrase `SAUVEGARDE_CLE`, secret GitHub, refus
  sans elle), gardée **7 jours** en artefact.
- Contenu : structure, politiques et déclencheurs de Privio dans auth/storage/realtime,
  données des tables « garde » de `scripts/sauvegarde/tables.txt`, historique des
  migrations, tâches pg_cron. **Jamais** les messages, médias, sondages, signalements,
  codes, sessions ni jetons.
- Chaque table doit être classée (garde/exclu) : la CI échoue sinon ; une table inconnue
  du projet hébergé est retirée de la sauvegarde avec un avertissement.
- Restauration dans un projet neuf (`scripts/sauvegarde/restaurer.sh`, docs/SAUVEGARDE.md) ;
  les droits par défaut sont posés **avant** la structure (sinon un projet neuf ouvrirait
  les tables et fonctions restaurées à anon). La purge est relancée après (TTL-009).
- **Preuve en CI** : sauvegarde de la base remplie par le test d'intégration, base remise à
  neuf sans migration, restauration, comparaison (lignes gardées, tables exclues vides,
  541 droits, politiques, déclencheurs, tâches, historique).

## F1 — Canal de production
- Workflow manuel « Publier en production » : entrée N = une version déjà publiée sur
  staging (donc verte). L'APK est reconstruit depuis le même commit, même numéro, même clé
  (obligatoire), mais lit `canal-production` ; publication `production-0.1.0-N` (version à
  part entière) et mise à jour de `canal-production/version.json`.
- Les téléphones installés depuis la production ne reçoivent que les versions validées ;
  les téléphones de test restent sur staging (chaque version verte).
- Lancé par le propriétaire (GitHub → Actions) ou par Claude sur sa demande explicite.

## Restent à la main du propriétaire
Secret `SAUVEGARDE_CLE` ; limite de SMS par heure ; vérifier qu'aucun numéro de test
n'existe dans Auth → Phone du projet hébergé (ils ne sont configurés qu'en local).
