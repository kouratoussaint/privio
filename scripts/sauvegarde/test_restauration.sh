#!/usr/bin/env bash
# Lot 6.2 (ADR-069) — preuve de restauration, en CI, sur la base Supabase locale remplie par
# le test d'intégration :
#   1. sauvegarde chiffrée (sauvegarder.sh --local) ;
#   2. base remise à neuf, SANS aucune migration (comme un projet Supabase neuf) ;
#   3. restauration (restaurer.sh) ;
#   4. comparaison avant / après : lignes des tables gardées, tables exclues vides, droits
#      (tables, fonctions, schémas, droits par défaut), politiques et déclencheurs hors de
#      public/private, tâches planifiées, historique des migrations.
# À la fin, la base contient la restauration (les étapes suivantes de la CI la vérifient aussi).
set -euo pipefail
RACINE=$(cd "$(dirname "$0")/../.." && pwd)
ICI="$RACINE/scripts/sauvegarde"
DB=postgresql://postgres:postgres@127.0.0.1:54322/postgres
export SAUVEGARDE_CLE="essai-ci-$(date +%s)-phrase-de-test"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

etat() {
  local f=$1
  {
    while read -r sorte table; do
      echo "$sorte $table $(psql "$DB" -At -c "select count(*) from $table")"
    done < <(sed 's/#.*//' "$ICI/tables.txt" | awk 'NF==2' | sort)
    psql "$DB" -At <<'SQL'
with acl(kind, name, items) as (
  select 'rel', n.nspname || '.' || c.relname, c.relacl
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'private') and c.relkind in ('r', 'v', 'S', 'p')
  union all
  select 'fn', n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', p.proacl
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'private')
  union all
  select 'schema', nspname, nspacl from pg_namespace where nspname in ('public', 'private')
)
select 'droits ' || kind || ' ' || name || ' ' || coalesce((
  select string_agg(x::text, ',' order by x::text)
  from unnest(items) x where x::text !~ '^(postgres|supabase_admin)='), '-') from acl
union all
select 'politique ' || schemaname || '.' || tablename || '.' || policyname || ' ' || cmd || ' ' || coalesce(qual, '') || ' ' || coalesce(with_check, '')
from pg_policies
union all
select 'declencheur ' || n.nspname || '.' || c.relname || '.' || t.tgname
from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
where not t.tgisinternal
union all
select 'defaut ' || pg_get_userbyid(defaclrole) || ' ' || coalesce(defaclnamespace::regnamespace::text, '-')
  || ' ' || defaclobjtype::text || ' ' || defaclacl::text
from pg_default_acl where pg_get_userbyid(defaclrole) = 'postgres' and defaclnamespace::regnamespace::text <> 'storage'
union all
select 'rls ' || n.nspname || '.' || c.relname || ' ' || c.relrowsecurity::text
from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind = 'r' and n.nspname in ('public', 'private')
union all
select 'tache ' || jobname || ' ' || schedule || ' ' || command from cron.job
union all
select 'migration ' || version from supabase_migrations.schema_migrations
union all
select 'publication ' || pubname || ' ' || schemaname || '.' || tablename from pg_publication_tables
order by 1;
SQL
  } > "$f"
}

etat "$T/avant.txt"
"$ICI/sauvegarder.sh" "$T/archive" --local > "$T/sauvegarde.log" 2>&1 || { cat "$T/sauvegarde.log"; exit 1; }
grep -E "tables sauvegardées|✅" "$T/sauvegarde.log"

# Projet neuf : mêmes services, aucune migration.
mkdir -p "$T/vierge/supabase/migrations"
cp "$RACINE/supabase/config.toml" "$T/vierge/supabase/"
supabase db reset --workdir "$T/vierge" > /dev/null
test "$(psql "$DB" -At -c "select count(*) from pg_tables where schemaname in ('public', 'private')")" = "0"

"$ICI/restaurer.sh" "$T/archive/"*.gpg "$DB" 2>&1 | grep -v "^ *$" | tail -1
etat "$T/apres.txt"

# Attendu après restauration : tables « exclu » de Privio (public, private) vides, tout le
# reste identique. Hors comparaison : ce que la plateforme gère seule (tables « exclu » des
# autres schémas, comme ses propres migrations ; partitions quotidiennes de Realtime).
normaliser() {
  awk '$1 == "exclu" && $2 !~ /^(public|private)\./ { next }
       $1 == "publication" && $3 ~ /^realtime\.messages_/ { next }
       { print }' "$1"
}
normaliser "$T/avant.txt" | awk '$1 == "exclu" { $3 = 0 } { print }' > "$T/attendu.txt"
normaliser "$T/apres.txt" > "$T/obtenu.txt"
if ! diff "$T/attendu.txt" "$T/obtenu.txt" > "$T/ecarts.txt"; then
  echo "::error::La restauration diffère de la base sauvegardée :"
  head -40 "$T/ecarts.txt"
  exit 1
fi
echo "✅ restauration identique : $(grep -c '^garde' "$T/avant.txt") tables gardées ($(awk '$1=="garde"{s+=$3} END{print s}' "$T/avant.txt") lignes), $(grep -c '^droits' "$T/avant.txt") droits, $(grep -c '^politique' "$T/avant.txt") politiques, $(grep -c '^tache' "$T/avant.txt") tâches ; messages et médias non sauvegardés ($(awk '$1=="exclu" && $2=="public.messages"{print $3}' "$T/avant.txt") messages écartés)"
