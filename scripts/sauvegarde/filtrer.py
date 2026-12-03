#!/usr/bin/env python3
"""Lot 6.2 (ADR-069) — ne garde, dans un export de données (pg_dump --data-only, format
COPY), que les tables marquées « garde » dans tables.txt.

Toute autre table est retirée : les tables « exclu » (normalement déjà écartées à l'export)
et les tables inconnues (par exemple une table ajoutée par Supabase à son schéma auth),
signalées par un avertissement. Une table n'entre donc jamais dans la sauvegarde sans
décision.

Usage : filtrer.py tables.txt entree.sql sortie.sql
"""
import re
import sys
from pathlib import Path

COPY = re.compile(r'^COPY "([^"]+)"\."([^"]+)" ')


def lire_tables(texte):
    garde, exclu = set(), set()
    for ligne in texte.splitlines():
        ligne = ligne.split("#", 1)[0].strip()
        if not ligne:
            continue
        sorte, table = ligne.split()
        (garde if sorte == "garde" else exclu if sorte == "exclu" else None).add(table)
    if garde & exclu:
        raise SystemExit(f"Tables à la fois gardées et exclues : {sorted(garde & exclu)}")
    return garde, exclu


def filtrer(lignes, garde):
    """Renvoie (lignes gardées, tables gardées, tables retirées)."""
    sortie, gardees, retirees = [], [], []
    garder = True
    dans_copy = False
    for ligne in lignes:
        if not dans_copy:
            m = COPY.match(ligne)
            if m:
                table = f"{m.group(1)}.{m.group(2)}"
                dans_copy = True
                garder = table in garde
                (gardees if garder else retirees).append(table)
                if garder:
                    sortie.append(ligne)
                continue
            # Hors bloc COPY : réglages de session et valeurs des séquences (sans contenu).
            sortie.append(ligne)
        else:
            if garder:
                sortie.append(ligne)
            if ligne.rstrip("\n") == "\\.":
                dans_copy = False
                garder = True
    return sortie, gardees, retirees


def main():
    tables, entree, sortie = sys.argv[1:4]
    garde, exclu = lire_tables(Path(tables).read_text(encoding="utf-8"))
    with open(entree, encoding="utf-8") as f:
        lignes, gardees, retirees = filtrer(f.readlines(), garde)
    with open(sortie, "w", encoding="utf-8") as f:
        f.writelines(lignes)
    inconnues = [t for t in retirees if t not in exclu]
    for t in inconnues:
        print(f"::warning::Table inconnue non sauvegardée : {t} (à classer dans scripts/sauvegarde/tables.txt)")
    print(f"{len(gardees)} tables sauvegardées, {len(retirees)} retirées ({len(inconnues)} inconnues).")


if __name__ == "__main__":
    main()
