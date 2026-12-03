#!/usr/bin/env bash
# Lot 6.2 (ADR-069, décision E1) — sauvegarde chiffrée de la base Privio.
#
# Usage : SAUVEGARDE_CLE=… scripts/sauvegarde/sauvegarder.sh DOSSIER --linked|--local|--db-url URL
#
# Produit DOSSIER/privio-sauvegarde-AAAA-MM-JJ.tar.gz.gpg (AES-256, phrase SAUVEGARDE_CLE) :
#   roles.sql       rôles de la base
#   schema.sql      structure de toutes les tables et fonctions
#   annexes.sql     politiques et déclencheurs de Privio dans auth, storage et realtime
#   donnees.sql     données des tables « garde » de tables.txt (comptes, groupes, réglages,
#                   console) — jamais les messages, les médias, les codes ni les jetons
#   historique.sql  migrations appliquées, structure et liste (les suivantes s'appliquent normalement)
#   taches.sql      tâches planifiées (purges, rappels, alertes)
# Rien n'est écrit en clair hors d'un dossier temporaire effacé à la fin.
set -euo pipefail

ICI=$(cd "$(dirname "$0")" && pwd)
DOSSIER=${1:?dossier de sortie}
shift
CONNEXION=("$@")
[ ${#CONNEXION[@]} -gt 0 ] || { echo "Connexion manquante (--linked, --local ou --db-url)" >&2; exit 2; }
if [ -z "${SAUVEGARDE_CLE:-}" ]; then
  echo "::error::Phrase de chiffrement SAUVEGARDE_CLE absente : aucune sauvegarde en clair." >&2
  exit 1
fi
if [ ${#SAUVEGARDE_CLE} -lt 20 ]; then
  echo "::error::SAUVEGARDE_CLE trop courte (20 caractères au moins)." >&2
  exit 1
fi

TRAVAIL=$(mktemp -d)
trap 'rm -rf "$TRAVAIL"' EXIT
CLAIR="$TRAVAIL/privio-sauvegarde"
mkdir -p "$CLAIR" "$DOSSIER"

EXCLURE=()
while read -r sorte table; do
  [ "$sorte" = exclu ] && EXCLURE+=(-x "$table")
done < <(sed 's/#.*//' "$ICI/tables.txt" | awk 'NF==2')

supabase db dump "${CONNEXION[@]}" --role-only -f "$CLAIR/roles.sql"
supabase db dump "${CONNEXION[@]}" -f "$CLAIR/schema.sql"
supabase db dump "${CONNEXION[@]}" -s auth,storage,realtime -f "$TRAVAIL/geres.sql"
python3 "$ICI/annexes.py" "$TRAVAIL/geres.sql" > "$CLAIR/annexes.sql"
supabase db dump "${CONNEXION[@]}" --data-only --use-copy "${EXCLURE[@]}" -f "$TRAVAIL/donnees_brutes.sql"
python3 "$ICI/filtrer.py" "$ICI/tables.txt" "$TRAVAIL/donnees_brutes.sql" "$CLAIR/donnees.sql"
rm -f "$TRAVAIL/donnees_brutes.sql"
supabase db dump "${CONNEXION[@]}" -s supabase_migrations -f "$TRAVAIL/historique_schema.sql"
supabase db dump "${CONNEXION[@]}" --data-only --use-copy -s supabase_migrations -f "$TRAVAIL/historique_donnees.sql"
cat "$TRAVAIL/historique_schema.sql" "$TRAVAIL/historique_donnees.sql" > "$CLAIR/historique.sql"
# Tâches planifiées (pg_cron) : leurs lignes ne sortent pas dans l'export de données.
supabase db query "${CONNEXION[@]}" --agent no -o json \
  "select jobname, schedule, command from cron.job order by jobid" > "$TRAVAIL/taches.json"
python3 - "$TRAVAIL/taches.json" > "$CLAIR/taches.sql" <<'PY'
import json, sys
q = lambda v: "'" + str(v).replace("'", "''") + "'"
donnees = json.load(open(sys.argv[1], encoding="utf-8"))
lignes = donnees["rows"] if isinstance(donnees, dict) else donnees
for t in lignes:
    print(f"select cron.schedule({q(t['jobname'])}, {q(t['schedule'])}, {q(t['command'])});")
print(f"-- {len(lignes)} tâches", file=sys.stderr)
PY

JOUR=$(date -u +%Y-%m-%d)
cat > "$CLAIR/LISEZMOI.txt" <<EOF
Sauvegarde Privio du $(date -u +"%Y-%m-%d %H:%M") UTC (commit ${GITHUB_SHA:-local}).
Restauration : docs/SAUVEGARDE.md du dépôt (scripts/sauvegarde/restaurer.sh).
EOF

ARCHIVE="$DOSSIER/privio-sauvegarde-$JOUR.tar.gz.gpg"
tar -C "$TRAVAIL" -czf - privio-sauvegarde \
  | gpg --batch --yes --quiet --symmetric --cipher-algo AES256 --pinentry-mode loopback \
      --passphrase-fd 3 -o "$ARCHIVE" 3<<<"$SAUVEGARDE_CLE"
echo "✅ $(basename "$ARCHIVE") : $(du -h "$ARCHIVE" | cut -f1) (chiffrée)"
