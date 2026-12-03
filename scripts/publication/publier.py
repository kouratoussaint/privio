#!/usr/bin/env python3
"""Lot 6.4 (ADR-060) — publication automatique d'une version de Privio (décision B2).

Appelé par la CI après une exécution verte sur main. Publie l'APK de chaque processeur dans
une « Release » GitHub du dépôt public (étiquette « staging-0.1.0-N », préversion), puis met
à jour le canal « canal-staging » : son fichier version.json est ce que l'application lit à
chaque ouverture (adresse stable, servie par le CDN de GitHub, sans limite d'appels).

Rien n'est publié si l'application n'a pas changé depuis la dernière version publiée
(serveur, documentation ou CI seulement : inutile de déranger les téléphones).

La note de version vient de docs/NOTES_DE_VERSION.md : les entrées (« ## Titre ») pas
encore publiées, avec leurs rubriques « ### Ajouts », « ### Améliorations »,
« ### Corrections ». Une entrée portant la ligne « Obligatoire : oui » rend la version
obligatoire (les versions plus anciennes ne s'ouvrent plus que sur la mise à jour).

Lot 6.2 (ADR-069, décision F1) : le même script publie sur le canal « production »
(étiquettes « production-0.1.0-N », canal « canal-production »), lancé à la main par le
workflow « Publier en production » une fois la version validée sur téléphone.

Usage : publier.py --build N --commit SHA --arm64 APK --b32 APK [--repo propriétaire/dépôt]
        [--canal staging|production] [--essai]   (--essai : affiche sans rien publier)
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

RACINE = Path(__file__).resolve().parents[2]
NOTES = RACINE / "docs" / "NOTES_DE_VERSION.md"
RUBRIQUES = {"ajouts": "ajouts", "améliorations": "ameliorations", "ameliorations": "ameliorations",
             "corrections": "corrections"}
HISTORIQUE = 20


def lire_notes(texte):
    """Entrées du fichier, la plus récente d'abord : titre, rubriques, obligatoire."""
    entrees = []
    courante = None
    rubrique = None
    for ligne in texte.splitlines():
        if ligne.startswith("## "):
            courante = {"title": ligne[3:].strip(), "ajouts": [], "ameliorations": [],
                        "corrections": [], "obligatoire": False}
            entrees.append(courante)
            rubrique = None
        elif courante is None:
            continue
        elif ligne.startswith("### "):
            rubrique = RUBRIQUES.get(ligne[4:].strip().lower())
        elif re.match(r"^\s*Obligatoire\s*:\s*oui\s*$", ligne, re.I):
            courante["obligatoire"] = True
        elif ligne.startswith("- ") and rubrique:
            courante[rubrique].append(ligne[2:].strip())
        elif ligne.startswith("  ") and rubrique and courante[rubrique]:
            courante[rubrique][-1] += " " + ligne.strip()
    return entrees


def notes_a_publier(entrees, deja):
    """Entrées pas encore publiées ; aucune : une note générique."""
    nouvelles = [e for e in entrees if e["title"] not in set(deja)]
    if nouvelles:
        return nouvelles
    return [{"title": "Corrections et améliorations", "ajouts": [],
             "ameliorations": ["Améliorations et corrections diverses."], "corrections": [],
             "obligatoire": False}]


def manifeste(ancien, canal, build, commit, apks, notes, maintenant):
    """Nouveau version.json : dernière version, version minimale, historique."""
    nom = f"0.1.0+{build}"
    publiees = [n["title"] for n in notes if n["title"] != "Corrections et améliorations"]
    propres = [{k: n[k] for k in ("title", "ajouts", "ameliorations", "corrections")} for n in notes]
    derniere = {"name": nom, "build": build, "published_at": maintenant, "commit": commit,
                "apk": apks, "notes": propres}
    historique = [{k: derniere[k] for k in ("name", "build", "published_at", "notes")}]
    if ancien:
        historique += [h for h in ancien.get("history", []) if h.get("build") != build]
    min_build = build if any(n.get("obligatoire") for n in notes) else (ancien or {}).get("min_build", 0)
    return {"canal": canal, "min_build": min_build, "latest": derniere,
            "history": historique[:HISTORIQUE],
            "published_titles": list(dict.fromkeys((ancien or {}).get("published_titles", []) + publiees))}


def drapeaux_version(canal):
    """Lot 6.2 (ADR-069) : une version de production est une version à part entière (la plus
    récente affichée sur la page du dépôt) ; une version staging reste une préversion."""
    return ["--latest"] if canal == "production" else ["--prerelease", "--latest=false"]


def corps_release(notes):
    lignes = []
    for n in notes:
        lignes.append(f"## {n['title']}")
        for cle, titre in (("ajouts", "Ajouts"), ("ameliorations", "Améliorations"),
                           ("corrections", "Corrections")):
            if n[cle]:
                lignes.append(f"### {titre}")
                lignes += [f"- {x}" for x in n[cle]]
        lignes.append("")
    return "\n".join(lignes)


def sh(*args, check=True):
    return subprocess.run(args, check=check, capture_output=True, text=True)


def empreinte(chemin):
    h = hashlib.sha256()
    with open(chemin, "rb") as f:
        for bloc in iter(lambda: f.read(1 << 20), b""):
            h.update(bloc)
    return h.hexdigest()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--build", type=int, required=True)
    p.add_argument("--commit", required=True)
    p.add_argument("--arm64", required=True)
    p.add_argument("--b32", required=True)
    p.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", "kouratoussaint/privio"))
    p.add_argument("--canal", default="staging", choices=["staging", "production"])
    p.add_argument("--essai", action="store_true")
    a = p.parse_args()
    canal_tag = f"canal-{a.canal}"
    travail = Path(tempfile.mkdtemp())

    # 1. Dernière version publiée sur ce canal.
    ancien = None
    r = sh("gh", "release", "download", canal_tag, "--repo", a.repo, "-p", "version.json",
           "-D", str(travail), check=False)
    if r.returncode == 0 and (travail / "version.json").exists():
        ancien = json.loads((travail / "version.json").read_text(encoding="utf-8"))
    if ancien:
        avant = ancien["latest"]["commit"]
        if ancien["latest"]["build"] >= a.build:
            print(f"Version {a.build} déjà publiée ou plus ancienne que {ancien['latest']['build']}.")
            return 0
        connu = sh("git", "cat-file", "-e", f"{avant}^{{commit}}", check=False).returncode == 0
        if connu and sh("git", "diff", "--quiet", avant, a.commit, "--", "apps/mobile",
                        "docs/NOTES_DE_VERSION.md", check=False).returncode == 0:
            print(f"Application inchangée depuis la version {ancien['latest']['name']} : rien à publier.")
            return 0

    # 2. Note de version et fichiers.
    notes = notes_a_publier(lire_notes(NOTES.read_text(encoding="utf-8")),
                            (ancien or {}).get("published_titles", []))
    tag = f"{a.canal}-0.1.0-{a.build}"
    base = f"https://github.com/{a.repo}/releases/download/{tag}"
    apks = {}
    fichiers = []
    for abi, chemin in (("arm64", a.arm64), ("32bits", a.b32)):
        nom = f"privio-0.1.0-{a.build}-{abi}.apk"
        cible = travail / nom
        shutil.copyfile(chemin, cible)
        fichiers.append(str(cible))
        apks[abi] = {"url": f"{base}/{nom}", "sha256": empreinte(cible), "bytes": cible.stat().st_size}
    maintenant = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    nouveau = manifeste(ancien, a.canal, a.build, a.commit, apks, notes, maintenant)
    (travail / "version.json").write_text(json.dumps(nouveau, ensure_ascii=False, indent=1), encoding="utf-8")
    (travail / "notes.md").write_text(corps_release(notes), encoding="utf-8")
    print(json.dumps(nouveau["latest"]["notes"], ensure_ascii=False, indent=1))
    if a.essai:
        print("Essai : rien n'est publié.")
        return 0

    # 3. Publication : la version, puis le canal (les téléphones ne voient la version
    #    qu'une fois ses fichiers en ligne).
    sh("gh", "release", "create", tag, *fichiers, "--repo", a.repo, "--target", a.commit,
       *drapeaux_version(a.canal), "--title", f"Privio 0.1.0+{a.build} ({a.canal})",
       "--notes-file", str(travail / "notes.md"))
    if sh("gh", "release", "view", canal_tag, "--repo", a.repo, check=False).returncode != 0:
        sh("gh", "release", "create", canal_tag, "--repo", a.repo, "--target", a.commit,
           "--prerelease", "--title", f"Canal de mise à jour ({a.canal})",
           "--notes", "Fichier lu par l'application à chaque ouverture (version.json). Ne pas supprimer.")
    sh("gh", "release", "upload", canal_tag, str(travail / "version.json"), "--repo", a.repo, "--clobber")
    obligatoire = " (obligatoire)" if nouveau["min_build"] == a.build else ""
    print(f"Publiée : 0.1.0+{a.build}{obligatoire} → {base}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
