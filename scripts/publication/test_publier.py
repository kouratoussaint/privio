"""Tests du script de publication (lot 6.4) : lecture des notes, entrées nouvelles,
version obligatoire, historique."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import publier  # noqa: E402

TEXTE = """# Notes de version

Introduction ignorée.

## Mises à jour dans l'application
Obligatoire : oui
### Ajouts
- Privio vérifie à chaque ouverture
  s'il existe une nouvelle version.
### Améliorations
- Réglages des vidéos.

## Documents PDF
### Ajouts
- Envoyer un PDF.
### Corrections
- Rien.
"""


class Tests(unittest.TestCase):
    def test_drapeaux_version(self):
        self.assertEqual(publier.drapeaux_version("production"), ["--latest"])
        self.assertEqual(publier.drapeaux_version("staging"), ["--prerelease", "--latest=false"])

    def test_lecture(self):
        e = publier.lire_notes(TEXTE)
        self.assertEqual([x["title"] for x in e], ["Mises à jour dans l'application", "Documents PDF"])
        self.assertEqual(e[0]["ajouts"], ["Privio vérifie à chaque ouverture s'il existe une nouvelle version."])
        self.assertTrue(e[0]["obligatoire"])
        self.assertFalse(e[1]["obligatoire"])
        self.assertEqual(e[1]["corrections"], ["Rien."])

    def test_nouvelles_entrees(self):
        e = publier.lire_notes(TEXTE)
        self.assertEqual(len(publier.notes_a_publier(e, [])), 2)
        n = publier.notes_a_publier(e, ["Documents PDF"])
        self.assertEqual([x["title"] for x in n], ["Mises à jour dans l'application"])
        n = publier.notes_a_publier(e, ["Documents PDF", "Mises à jour dans l'application"])
        self.assertEqual(n[0]["title"], "Corrections et améliorations")

    def test_manifeste(self):
        e = publier.lire_notes(TEXTE)
        apks = {"arm64": {"url": "u", "sha256": "s", "bytes": 1}}
        m1 = publier.manifeste(None, "staging", 105, "abc", apks, e[1:], "t1")
        self.assertEqual(m1["min_build"], 0)
        self.assertEqual(m1["published_titles"], ["Documents PDF"])
        m2 = publier.manifeste(m1, "staging", 110, "def", apks, e[:1], "t2")
        self.assertEqual(m2["min_build"], 110, "entrée « Obligatoire : oui »")
        self.assertEqual([h["build"] for h in m2["history"]], [110, 105])
        self.assertEqual(m2["latest"]["notes"][0]["ajouts"][0][:6], "Privio")
        self.assertNotIn("obligatoire", m2["latest"]["notes"][0])
        m3 = publier.manifeste(m2, "staging", 111, "ghi", apks,
                               publier.notes_a_publier(e, m2["published_titles"]), "t3")
        self.assertEqual(m3["min_build"], 110, "la version minimale reste")
        self.assertEqual(m3["published_titles"], ["Documents PDF", "Mises à jour dans l'application"])

    def test_fichier_du_depot(self):
        e = publier.lire_notes(publier.NOTES.read_text(encoding="utf-8"))
        self.assertTrue(e, "au moins une entrée")
        for x in e:
            self.assertTrue(x["ajouts"] or x["ameliorations"] or x["corrections"], x["title"])


if __name__ == "__main__":
    unittest.main()
