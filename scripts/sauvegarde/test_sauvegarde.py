"""Tests des filtres de la sauvegarde (lot 6.2, ADR-069) : seules les tables « garde »
restent dans les données ; seuls les objets de Privio sont repris des schémas gérés."""
import sys
import unittest
from pathlib import Path

ICI = Path(__file__).parent
sys.path.insert(0, str(ICI))
import annexes  # noqa: E402
import filtrer  # noqa: E402

DONNEES = """SET session_replication_role = replica;
COPY "public"."profiles" ("id", "display_name") FROM stdin;
1\tAwa
2\tIssa\\nOuédraogo
\\.

COPY "public"."messages" ("id", "body") FROM stdin;
1\tsecret
\\.

COPY "auth"."nouvelle_table" ("id") FROM stdin;
9
\\.

SELECT pg_catalog.setval('"public"."seq"', 3, true);
"""

GERES = """CREATE OR REPLACE TRIGGER "on_auth_user_phone_sync" AFTER INSERT ON "auth"."users" FOR EACH ROW EXECUTE FUNCTION "private"."sync_user_contact"();

CREATE OR REPLACE TRIGGER "update_objects_updated_at" BEFORE UPDATE ON "storage"."objects" FOR EACH ROW EXECUTE FUNCTION "storage"."update_updated_at_column"();

CREATE POLICY "privio_voice_read" ON "storage"."objects" FOR SELECT TO "authenticated" USING (("bucket_id" = 'voice'::"text"));

CREATE POLICY "privio_long" ON "realtime"."messages" FOR SELECT
  USING (true);

ALTER TABLE "storage"."objects" ENABLE ROW LEVEL SECURITY;
"""


class Filtrer(unittest.TestCase):
    def test_tables(self):
        garde, exclu = filtrer.lire_tables((ICI / "tables.txt").read_text(encoding="utf-8"))
        self.assertIn("auth.users", garde)
        for t in ("public.messages", "storage.objects", "private.media_objects", "auth.sessions",
                  "private.polls", "private.reports"):
            self.assertIn(t, exclu)

    def test_seules_les_tables_gardees(self):
        lignes, gardees, retirees = filtrer.filtrer(DONNEES.splitlines(keepends=True), {"public.profiles"})
        texte = "".join(lignes)
        self.assertEqual(gardees, ["public.profiles"])
        self.assertEqual(retirees, ["public.messages", "auth.nouvelle_table"])
        self.assertIn("Issa\\nOuédraogo", texte)
        self.assertNotIn("secret", texte)
        self.assertNotIn("nouvelle_table", texte)
        self.assertIn("setval", texte)
        self.assertIn("SET session_replication_role", texte)

    def test_double_classement_refuse(self):
        with self.assertRaises(SystemExit):
            filtrer.lire_tables("garde public.a\nexclu public.a\n")


class Annexes(unittest.TestCase):
    def test_objets_de_privio(self):
        sortie, politiques, declencheurs = annexes.annexes(GERES)
        texte = "\n".join(sortie)
        self.assertEqual((politiques, declencheurs), (2, 1))
        self.assertIn('"on_auth_user_phone_sync"', texte)
        self.assertNotIn("update_objects_updated_at", texte)
        self.assertIn('DROP POLICY IF EXISTS "privio_voice_read" ON "storage"."objects";', texte)
        self.assertIn('FOR SELECT\n  USING (true);', texte)
        self.assertNotIn("ENABLE ROW LEVEL", texte)


if __name__ == "__main__":
    unittest.main()
