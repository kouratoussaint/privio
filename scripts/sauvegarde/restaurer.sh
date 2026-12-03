#!/usr/bin/env bash
# Lot 6.2 (ADR-069) — restauration d'une sauvegarde Privio dans un projet Supabase NEUF
# (aucune migration appliquée). Voir docs/SAUVEGARDE.md.
#
# Usage : SAUVEGARDE_CLE=… scripts/sauvegarde/restaurer.sh ARCHIVE.tar.gz.gpg "URL_POSTGRES"
#
# Ordre (procédure Supabase) : rôles, structure (et politiques/déclencheurs dans auth,
# storage, realtime), données (déclencheurs suspendus), historique
# des migrations, tâches planifiées ; puis la purge est relancée (exigence TTL-009).
set -euo pipefail

ARCHIVE=${1:?archive .tar.gz.gpg}
URL=${2:?adresse postgres du projet neuf}
[ -n "${SAUVEGARDE_CLE:-}" ] || { echo "SAUVEGARDE_CLE absente" >&2; exit 1; }

TRAVAIL=$(mktemp -d)
trap 'rm -rf "$TRAVAIL"' EXIT
gpg --batch --quiet --decrypt --pinentry-mode loopback --passphrase-fd 3 "$ARCHIVE" 3<<<"$SAUVEGARDE_CLE" \
  | tar -C "$TRAVAIL" -xzf -
S="$TRAVAIL/privio-sauvegarde"

# Rôles : ceux du projet neuf existent déjà (erreurs « already exists » sans effet).
psql "$URL" -q -f "$S/roles.sql" >/dev/null 2>&1 || true

# Droits par défaut AVANT de recréer les objets : un projet neuf donne d'office tous les
# droits à anon et authenticated sur ce qui est créé dans public, ce que la première
# migration retire. Sans cela, les tables et fonctions restaurées seraient ouvertes à anon.
{
  echo "alter default privileges for role postgres in schema public revoke all on tables from anon, authenticated, service_role;"
  echo "alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated, service_role;"
  echo "alter default privileges for role postgres in schema public revoke all on functions from anon, authenticated, service_role, public;"
  echo "alter default privileges for role postgres revoke execute on functions from public;"
  grep '^ALTER DEFAULT PRIVILEGES FOR ROLE "postgres"' "$S/schema.sql" | grep -v ' IN SCHEMA "private"' || true
} > "$TRAVAIL/droits.sql"
psql "$URL" -q -v ON_ERROR_STOP=1 --single-transaction -f "$TRAVAIL/droits.sql"
psql "$URL" -q -v ON_ERROR_STOP=1 --single-transaction -f "$S/schema.sql"
psql "$URL" -q -v ON_ERROR_STOP=1 --single-transaction -f "$S/annexes.sql"
psql "$URL" -q -v ON_ERROR_STOP=1 --single-transaction \
  -c "SET session_replication_role = replica" -f "$S/donnees.sql"
psql "$URL" -q -v ON_ERROR_STOP=1 --single-transaction -f "$S/historique.sql"
psql "$URL" -q -v ON_ERROR_STOP=1 --single-transaction -f "$S/taches.sql" >/dev/null
psql "$URL" -q -v ON_ERROR_STOP=1 -c "select private.purge_expired()" >/dev/null
echo "✅ sauvegarde restaurée ; purge relancée"
