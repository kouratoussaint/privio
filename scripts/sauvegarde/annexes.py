#!/usr/bin/env python3
"""Lot 6.2 (ADR-069) — objets que les migrations de Privio créent dans les schémas gérés par
Supabase (auth, storage, realtime), absents de l'export de structure standard :
- les politiques (lecture des fichiers privés, canal temps réel « user:<id> ») ;
- les déclencheurs qui appellent une fonction de Privio (schémas public ou private), par
  exemple ceux de auth.users.
Les objets propres à Supabase ne sont pas repris : le projet neuf a déjà les siens.

Usage : annexes.py export_auth_storage_realtime.sql > annexes.sql
"""
import re
import sys

POLITIQUE = re.compile(r'^CREATE POLICY "([^"]+)" ON ("[^"]+"\."[^"]+")')
DECLENCHEUR = re.compile(r'^CREATE (OR REPLACE )?TRIGGER .* EXECUTE FUNCTION "(public|private)"\.')


def instructions(lignes):
    """Regroupe les lignes en instructions terminées par « ; »."""
    courante = []
    for ligne in lignes:
        if not courante and not ligne.strip():
            continue
        courante.append(ligne.rstrip("\n"))
        if ligne.rstrip().endswith(";"):
            yield "\n".join(courante)
            courante = []


def annexes(texte):
    sortie, politiques, declencheurs = [], 0, 0
    for instr in instructions(texte.splitlines()):
        m = POLITIQUE.match(instr)
        if m:
            sortie.append(f'DROP POLICY IF EXISTS "{m.group(1)}" ON {m.group(2)};')
            sortie.append(instr)
            politiques += 1
        elif DECLENCHEUR.match(instr):
            sortie.append(instr)
            declencheurs += 1
    return sortie, politiques, declencheurs


def main():
    with open(sys.argv[1], encoding="utf-8") as f:
        sortie, p, d = annexes(f.read())
    print("\n".join(sortie))
    print(f"-- {p} politiques, {d} déclencheurs", file=sys.stderr)


if __name__ == "__main__":
    main()
