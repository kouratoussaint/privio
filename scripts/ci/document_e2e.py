#!/usr/bin/env python3
"""Test bout à bout des documents PDF (lot 7.6) contre un Supabase local COMPLET : envoi en
morceaux par document-send, quota journalier (5), nom du document, refus remboursés (fichier
qui n'est pas un PDF, PDF incomplet, PDF protégé par mot de passe), morceau manquant,
lecture réservée, idempotence, expiration et effacement physique.

Usage : document_e2e.py <API_URL> <CLÉ_PUBLIQUE> <JETON_A> <JETON_B> <CONVERSATION> <DB_URL>
"""
import json
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

API, KEY, TA, TB, CONV, DB = sys.argv[1:7]


def pdf(pages=3, filler=0, encrypt=False):
    """PDF minimal valide (pages vides), avec du remplissage pour forcer plusieurs morceaux."""
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>",
            b"<< /Type /Pages /Kids [" + b" ".join(b"%d 0 R" % (3 + i) for i in range(pages))
            + b"] /Count %d >>" % pages]
    objs += [b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>"] * pages
    if filler:
        objs.append(b"<< /Length %d >>\nstream\n" % filler + b"0" * filler + b"\nendstream")
    out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, o in enumerate(objs):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % (i + 1) + o + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for off in offsets:
        out += b"%010d 00000 n \n" % off
    trailer = b"<< /Size %d /Root 1 0 R" % (len(objs) + 1)
    if encrypt:
        trailer += b" /Encrypt << /Filter /Standard /V 2 /R 3 >>"
    out += b"trailer\n" + trailer + b" >>\nstartxref\n%d\n%%%%EOF\n" % xref
    return bytes(out)


DOC = pdf(filler=2_500_000)
PART = 1048576


def ok(label):
    print(f"✅ {label}")


def fail(label, detail):
    print(f"❌ {label}\n   {detail}")
    sys.exit(1)


def check(cond, label, detail=""):
    ok(label) if cond else fail(label, detail)


def http(method, path, body=None, token=None, headers=None):
    h = {"apikey": KEY, **(headers or {})}
    if token:
        h["Authorization"] = f"Bearer {token}"
    data = body if isinstance(body, (bytes, type(None))) else json.dumps(body).encode()
    if data is not None and not isinstance(body, bytes):
        h.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(API + path, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def sql(query):
    return subprocess.run(["psql", DB, "-tAc", query], check=True, capture_output=True,
                          text=True).stdout.strip()


def rpc(name, params, token):
    _, raw = http("POST", f"/rest/v1/rpc/{name}", params, token)
    return json.loads(raw) if raw else None


def login(phone):
    http("POST", "/auth/v1/otp", {"phone": phone})
    _, raw = http("POST", "/auth/v1/verify", {"type": "sms", "phone": phone, "token": "123456"})
    return json.loads(raw)["access_token"]


def call(token, step, body=b"", **params):
    q = urllib.parse.urlencode({"step": step, **params})
    status, raw = http("POST", "/functions/v1/document-send?" + q, body, token,
                       {"Content-Type": "application/octet-stream"})
    try:
        return status, json.loads(raw)
    except ValueError:
        return status, {"raw": raw[:200]}


def send_doc(token, data, name="Facture.pdf", cid=None, skip=None):
    cid = cid or str(uuid.uuid4())
    status, body = call(token, "start", conversation_id=CONV, client_msg_id=cid, bytes=len(data))
    if status != 200:
        return status, body, cid
    if body.get("state") == "sent":
        return status, body["message"], cid
    chunks = [data[i:i + PART] for i in range(0, len(data), PART)]
    for i, chunk in enumerate(chunks):
        if i == skip:
            continue
        status, body = call(token, "part", chunk, client_msg_id=cid, index=i)
        if status != 200:
            return status, body, cid
    status, body = call(token, "finish", conversation_id=CONV, client_msg_id=cid,
                        parts=len(chunks), name=name)
    return status, body, cid


def used(token):
    return rpc("get_document_quota", {}, token)["used"]


def count(bucket, name_like):
    return int(sql(f"select count(*) from storage.objects where bucket_id = '{bucket}' "
                   f"and name like '{name_like}'"))


def purge_and_wait(bucket, path):
    sql("select private.request_media_purge()")
    for _ in range(40):
        if count(bucket, path) == 0:
            return True
        time.sleep(0.5)
    return False


quota = rpc("get_document_quota", {}, TA)
check(quota["limit"] == 5 and quota["used"] == 0, "quota du jour : 5 documents, aucun utilisé", quota)

# --- Morceau manquant, puis envoi complet ------------------------------------------
cid = str(uuid.uuid4())
status, body, _ = send_doc(TA, DOC, name="Facture novembre.pdf", cid=cid, skip=1)
check(status == 409 and body.get("error") == "MEDIA_INCOMPLETE" and body.get("missing") == [1],
      "morceau manquant : document non publié, le serveur dit lequel", f"{status} {body}")
status, _ = call(TA, "part", DOC[PART:2 * PART], client_msg_id=cid, index=1)
check(status == 200, "le morceau manquant est renvoyé seul")
status, msg = call(TA, "finish", conversation_id=CONV, client_msg_id=cid, parts=3,
                   name="  Facture novembre.pdf ")
check(status == 200 and msg.get("body") == "Facture novembre.pdf" and msg.get("media_bytes") == len(DOC),
      "document publié avec son nom et sa taille réelle", f"{status} {msg}")
PATH = msg["media_path"]
check(count("video-parts", f"{PATH}/%") == 0, "morceaux effacés après l'assemblage")
check(used(TA) == 1, "1 document décompté")
status, again, _ = send_doc(TA, DOC, cid=cid)
check(status == 200 and again["id"] == msg["id"] and used(TA) == 1,
      "renvoi (même identifiant client) : même message, pas de second débit", f"{status} {again}")

# --- Lecture réservée ----------------------------------------------------------------
rows = rpc("get_messages", {"p_conversation_id": CONV}, TB)
row = next(r for r in rows if r["id"] == msg["id"])
check(row["kind"] == "document" and row["media_bytes"] == len(DOC), "le destinataire voit le nom et la taille", row)
status, got = http("GET", f"/storage/v1/object/authenticated/documents/{PATH}", token=TB)
check(status == 200 and got == DOC, "le destinataire télécharge le PDF intact", status)
status, _ = http("GET", f"/storage/v1/object/authenticated/documents/{PATH}")
check(status != 200, f"sans jeton : refusé ({status})")
status, _ = http("GET", f"/storage/v1/object/public/documents/{PATH}")
check(status != 200, f"aucune URL publique ({status})")
TC = login("+22670000003")
status, _ = http("GET", f"/storage/v1/object/authenticated/documents/{PATH}", token=TC)
check(status != 200, f"un tiers ne peut pas télécharger le document ({status})")
status, _ = http("POST", f"/storage/v1/object/documents/{CONV}/{uuid.uuid4()}.pdf", DOC, TB,
                 {"Content-Type": "application/pdf"})
check(status >= 400, f"dépôt direct refusé à l'application ({status})")

# --- Fichiers refusés : remboursés ---------------------------------------------------
status, body, _ = send_doc(TA, b"MZ" + b"\0" * 5000, name="virus.pdf")
check(status == 422 and body.get("error") == "MEDIA_INVALID", "fichier qui n'est pas un PDF : refusé",
      f"{status} {body}")
status, body, _ = send_doc(TA, DOC[:200000], name="coupé.pdf")
check(status == 422 and body.get("error") == "MEDIA_INVALID", "PDF incomplet : refusé", f"{status} {body}")
status, body, _ = send_doc(TA, pdf(encrypt=True), name="secret.pdf")
check(status == 422 and body.get("error") == "DOCUMENT_PROTECTED", "PDF protégé par mot de passe : refusé",
      f"{status} {body}")
status, body, _ = send_doc(TA, pdf(), name="\u0007bip.pdf")
check(status == 422 and body.get("error") == "BODY_INVALID", "nom avec caractère de contrôle : refusé",
      f"{status} {body}")
check(used(TA) == 2, "fichiers refusés : remboursés ; nom refusé : réservation gardée pour un nouvel essai")
sql("update private.media_objects set created_at = now() - interval '2 hours' "
    "where bucket = 'documents' and state = 'reserved'")
sql("select private.purge_expired()")
check(used(TA) == 1, "réservation abandonnée : remboursée au bout d'une heure")
status, body = call(TA, "start", conversation_id=CONV, client_msg_id=str(uuid.uuid4()), bytes=11_000_000)
check(status == 413 and body.get("error") == "MEDIA_TOO_LARGE", "document annoncé de 11 Mo : refusé d'emblée",
      f"{status} {body}")

# --- Limite de 5 par jour ------------------------------------------------------------
for i in range(4):
    status, body, _ = send_doc(TA, pdf(), name=f"Note {i + 2}.pdf")
    check(status == 200, f"document {i + 2}/5 envoyé", f"{status} {body}")
status, body, _ = send_doc(TA, pdf(), name="Trop.pdf")
check(status == 429 and body.get("error") == "DOCUMENT_QUOTA_REACHED", "6e document du jour : refusé",
      f"{status} {body}")

# --- Expiration et effacement physique ----------------------------------------------
sql(f"update public.messages set sent_at = now() - interval '10 minutes', "
    f"expires_at = now() - interval '1 second' where id = '{msg['id']}'")
status, _ = http("GET", f"/storage/v1/object/authenticated/documents/{PATH}", token=TB)
check(status != 200, f"document expiré : téléchargement refusé immédiatement ({status})")
sql("select private.purge_expired()")
check(purge_and_wait("documents", PATH), "document expiré effacé du stockage par media-purge")
print("Test bout à bout des documents : OK")
