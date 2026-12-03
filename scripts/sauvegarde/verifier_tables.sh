#!/usr/bin/env bash
# Lot 6.2 (ADR-069) — chaque table de la base (après migrations) doit être classée
# « garde » ou « exclu » dans scripts/sauvegarde/tables.txt. Une table nouvelle sans
# décision fait échouer la CI.
# Usage : DATABASE_URL=postgresql://… scripts/sauvegarde/verifier_tables.sh
set -euo pipefail
ICI=$(cd "$(dirname "$0")" && pwd)
DB=${DATABASE_URL:?DATABASE_URL}

# Mêmes schémas que ceux exportés par « supabase db dump --data-only ».
base=$(psql "$DB" -At -c "
  select n.nspname || '.' || c.relname
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind in ('r', 'p') and not c.relispartition
    and n.nspname !~ '^(information_schema|pg_.*|graphql|graphql_public|pgsodium|pgsodium_masks|pgtle|repack|tiger|tiger_data|timescaledb_.*|_timescaledb_.*|topology|vault|etl|extensions|pgbouncer|realtime|supabase_migrations|_analytics|_realtime|_supavisor)$'
  order by 1" | sort -u)
liste=$(sed 's/#.*//' "$ICI/tables.txt" | awk 'NF==2 {print $2}' | sort)

doublons=$(echo "$liste" | uniq -d)
manquantes=$(comm -23 <(echo "$base") <(echo "$liste" | sort -u))
if [ -n "$doublons" ]; then
  echo "::error::Tables classées deux fois dans tables.txt : $doublons"; exit 1
fi
if [ -n "$manquantes" ]; then
  echo "::error::Tables à classer (garde ou exclu) dans scripts/sauvegarde/tables.txt :"
  echo "$manquantes"; exit 1
fi
# Garde-fou : le contenu des messages et des médias n'est jamais sauvegardé.
for t in public.messages storage.objects private.media_objects private.polls private.poll_votes private.reports; do
  grep -qx "exclu $t" <(sed 's/#.*//;s/ *$//' "$ICI/tables.txt") \
    || { echo "::error::$t doit rester exclue de la sauvegarde"; exit 1; }
done
echo "✅ $(echo "$base" | wc -l) tables classées pour la sauvegarde ; messages et médias exclus"
