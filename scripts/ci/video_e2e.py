#!/usr/bin/env python3
"""Test bout à bout des vidéos (lot 7.5) contre un Supabase local COMPLET : envoi en morceaux
par video-send, quota journalier (2), métadonnées retirées par le serveur (position GPS, titre,
dates), aperçu nettoyé, lecture réservée, refus remboursés (fichier invalide, trop long),
morceau manquant, idempotence, annulation par la personne (lot 7.9), expiration et
effacement physique (vidéo, aperçu, morceaux).

Usage : video_e2e.py <API_URL> <CLÉ_PUBLIQUE> <JETON_A> <JETON_B> <CONVERSATION> <DB_URL>
"""
import json
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

API, KEY, TA, TB, CONV, DB = sys.argv[1:7]
FIX = Path(__file__).parent / "fixtures"
VIDEO = (FIX / "video_4s.mp4").read_bytes()
LONG = (FIX / "video_70s.mp4").read_bytes()
VOICE = (FIX / "vocal_5s.m4a").read_bytes()
THUMB = (FIX / "photo_640.jpg").read_bytes()
SECRET = b"PRIVIO-GPS-APERCU"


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
    status, raw = http("POST", "/functions/v1/video-send?" + q, body, token,
                       {"Content-Type": "application/octet-stream"})
    try:
        return status, json.loads(raw)
    except ValueError:
        return status, {"raw": raw[:200]}


def thumb_with_metadata(jpeg):
    seg = b"Exif\0\0MM\0*\0\0\0\x08" + SECRET
    return jpeg[:2] + bytes([0xFF, 0xE1]) + struct.pack(">H", len(seg) + 2) + seg + jpeg[2:]


def send_video(token, data, cid=None, part=16000, skip=None, caption=None, thumb=THUMB):
    """Envoi complet : réservation, morceaux (sauf l'index « skip »), fin."""
    cid = cid or str(uuid.uuid4())
    status, body = call(token, "start", conversation_id=CONV, client_msg_id=cid, bytes=len(data))
    if status != 200:
        return status, body, cid
    if body.get("state") == "sent":
        return status, body["message"], cid
    chunks = [data[i:i + part] for i in range(0, len(data), part)]
    for i, chunk in enumerate(chunks):
        if i == skip:
            continue
        status, body = call(token, "part", chunk, client_msg_id=cid, index=i)
        if status != 200:
            return status, body, cid
    params = {"conversation_id": CONV, "client_msg_id": cid, "parts": len(chunks)}
    if caption:
        params["caption"] = caption
    status, body = call(token, "finish", thumb, **params)
    return status, body, cid


def used(token):
    return rpc("get_video_quota", {}, token)["used"]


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


# --- Réglages et quota ---------------------------------------------------------------
quota = rpc("get_video_quota", {}, TA)
check(quota["limit"] == 2 and quota["used"] == 0, "quota du jour : 2 vidéos, aucune utilisée", quota)
check(SECRET.decode() not in VIDEO.decode("latin1") and b"12.3714" in VIDEO
      and b"PRIVIO-TITRE-SECRET" in VIDEO, "vidéo de départ : position GPS et titre présents")

# --- Morceau manquant : la vidéo n'est pas publiée, le morceau se renvoie seul ---------
cid = str(uuid.uuid4())
status, body, _ = send_video(TA, VIDEO, cid=cid, skip=1, caption="Fête à Ouaga")
check(status == 409 and body.get("error") == "MEDIA_INCOMPLETE" and body.get("missing") == [1],
      "morceau manquant : vidéo non publiée, le serveur dit lequel", f"{status} {body}")
check(used(TA) == 1, "réservation : 1 vidéo décomptée")
status, _ = call(TA, "part", VIDEO[16000:32000], client_msg_id=cid, index=1)
check(status == 200, "le morceau manquant est renvoyé seul")
status, msg = call(TA, "finish", thumb_with_metadata(THUMB), conversation_id=CONV, client_msg_id=cid,
                   parts=3, caption="Fête à Ouaga")
check(status == 200 and msg.get("media_width") == 320 and msg.get("media_height") == 180,
      "vidéo publiée (320 × 180, dimensions lues par le serveur)", f"{status} {msg}")
check(3900 <= (msg.get("media_duration_ms") or 0) <= 4200, "durée mesurée par le serveur : 4 s", msg)
check(msg.get("body") == "Fête à Ouaga", "légende publiée avec la vidéo", msg)
PATH = msg["media_path"]
check(count("video-parts", f"{PATH}/%") == 0, "morceaux effacés après l'assemblage")

status, again, _ = send_video(TA, VIDEO, cid=cid)
check(status == 200 and again["id"] == msg["id"] and used(TA) == 1,
      "renvoi (même identifiant client) : même message, pas de second débit", f"{status} {again}")
status, again = call(TA, "finish", THUMB, conversation_id=CONV, client_msg_id=cid, parts=3)
check(status == 200 and again["id"] == msg["id"], "fin renvoyée après une coupure : même message")

# --- Le destinataire reçoit une vidéo NETTOYÉE et son aperçu ------------------------
rows = rpc("get_messages", {"p_conversation_id": CONV}, TB)
row = next(r for r in rows if r["id"] == msg["id"])
check(row["kind"] == "video" and row["media_bytes"] and row["media_bytes"] > 0,
      "liste des messages : type « video » et taille pour « Télécharger · … Mo »", row)
status, video = http("GET", f"/storage/v1/object/authenticated/videos/{PATH}", token=TB)
check(status == 200 and video[4:8] == b"ftyp" and len(video) == row["media_bytes"],
      "le destinataire télécharge la vidéo MP4 (taille annoncée exacte)", status)
check(b"12.3714" not in video, "position GPS retirée par le serveur")
check(b"PRIVIO-TITRE-SECRET" not in video and b"udta" not in video, "titre et métadonnées retirés")
check(video.find(b"moov") < video.find(b"mdat"), "film réorganisé : lecture possible dès le début")
status, thumb = http("GET", f"/storage/v1/object/authenticated/videos/{PATH}.jpg", token=TB)
check(status == 200 and thumb[:2] == b"\xff\xd8" and SECRET not in thumb and b"Exif" not in thumb,
      "aperçu téléchargé, sans métadonnées", status)

status, _ = http("GET", f"/storage/v1/object/authenticated/videos/{PATH}")
check(status != 200, f"sans jeton : téléchargement refusé ({status})")
status, _ = http("GET", f"/storage/v1/object/public/videos/{PATH}")
check(status != 200, f"aucune URL publique ({status})")
TC = login("+22670000003")
status, _ = http("GET", f"/storage/v1/object/authenticated/videos/{PATH}", token=TC)
check(status != 200, f"un tiers ne peut pas télécharger la vidéo ({status})")
status, _ = http("GET", f"/storage/v1/object/authenticated/videos/{PATH}.jpg", token=TC)
check(status != 200, f"… ni son aperçu ({status})")
status, _ = http("POST", f"/storage/v1/object/videos/{CONV}/{uuid.uuid4()}.mp4", VIDEO, TB,
                 {"Content-Type": "video/mp4"})
check(status >= 400, f"dépôt direct dans le stockage refusé à l'application ({status})")
status, _ = http("POST", f"/storage/v1/object/video-parts/x/0", VIDEO, TB,
                 {"Content-Type": "application/octet-stream"})
check(status >= 400, f"dépôt direct d'un morceau refusé ({status})")
status, body = call(TC, "part", VIDEO[:100], client_msg_id=cid, index=0)
check(status == 409, f"impossible d'écrire dans la réservation d'un autre ({status} {body})")

# --- Fichiers refusés : remboursés ---------------------------------------------------
status, body, _ = send_video(TA, VOICE)
check(status == 422 and body.get("error") == "MEDIA_INVALID", "fichier son seul : refusé", f"{status} {body}")
status, body, _ = send_video(TA, LONG)
check(status == 422 and body.get("error") == "VIDEO_TOO_LONG", "vidéo de 70 s : refusée", f"{status} {body}")
check(used(TA) == 1, "fichiers refusés : quota remboursé (toujours 1 vidéo décomptée)")
status, body = call(TA, "start", conversation_id=CONV, client_msg_id=str(uuid.uuid4()), bytes=17_000_000)
check(status == 413 and body.get("error") == "MEDIA_TOO_LARGE", "vidéo annoncée de 17 Mo : refusée d'emblée",
      f"{status} {body}")
check(used(TA) == 1, "taille refusée : rien n'est décompté")

# --- Limite de 2 par jour ------------------------------------------------------------
status, body, _ = send_video(TA, VIDEO)
check(status == 200, "2e vidéo du jour envoyée", f"{status} {body}")
status, body, _ = send_video(TA, VIDEO)
check(status == 429 and body.get("error") == "VIDEO_QUOTA_REACHED", "3e vidéo du jour : refusée",
      f"{status} {body}")

# --- Envoi abandonné : réservation, morceaux et quota rendus --------------------------
cid2 = str(uuid.uuid4())
sql(f"update private.video_quota_daily set used = 0")
status, _ = call(TA, "start", conversation_id=CONV, client_msg_id=cid2, bytes=len(VIDEO))
call(TA, "part", VIDEO[:16000], client_msg_id=cid2, index=0)
ABANDON = sql(f"select path from private.media_objects where client_msg_id = '{cid2}'")
check(count("video-parts", f"{ABANDON}/%") == 1, "envoi interrompu : un morceau en attente")
sql(f"update private.media_objects set created_at = now() - interval '2 hours' where path = '{ABANDON}'")
sql("select private.purge_expired()")
check(purge_and_wait("video-parts", f"{ABANDON}/%"), "envoi abandonné : morceaux effacés par media-purge")
check(used(TA) == 0, "envoi abandonné : vidéo remboursée")

# --- Lot 7.9 : envoi annulé par la personne : vidéo rendue tout de suite -------------
cid3 = str(uuid.uuid4())
sql("update private.video_quota_daily set used = 0")
status, _ = call(TA, "start", conversation_id=CONV, client_msg_id=cid3, bytes=len(VIDEO))
call(TA, "part", VIDEO[:16000], client_msg_id=cid3, index=0)
CANCELLED = sql(f"select path from private.media_objects where client_msg_id = '{cid3}'")
check(used(TA) == 1, "annulation : vidéo décomptée pendant l'envoi")
status, body = call(TB, "abort", client_msg_id=cid3)
check(status == 200 and body.get("state") == "none" and used(TA) == 1,
      "annulation : impossible par une autre personne", f"{status} {body}")
status, body = call(TA, "abort", client_msg_id=cid3)
check(status == 200 and body.get("state") == "aborted", "annulation acceptée", f"{status} {body}")
check(used(TA) == 0, "annulation : vidéo rendue au compteur immédiatement")
check(count("video-parts", f"{CANCELLED}/%") == 0, "annulation : morceaux effacés aussitôt")
status, body = call(TA, "part", VIDEO[16000:32000], client_msg_id=cid3, index=1)
check(status != 200, "annulation : plus aucun morceau accepté", f"{status} {body}")
status, body = call(TA, "finish", THUMB, conversation_id=CONV, client_msg_id=cid3, parts=1)
check(status != 200, "annulation : la vidéo ne peut plus être publiée", f"{status} {body}")
status, body = call(TA, "abort", client_msg_id=cid3)
check(status == 200 and body.get("state") == "none", "annulation répétée : sans effet", f"{status} {body}")
check(sql(f"select count(*) from public.messages where client_msg_id = '{cid3}'") == "0",
      "annulation : aucun message créé")

# --- Expiration et effacement physique ----------------------------------------------
sql(f"update public.messages set sent_at = now() - interval '10 minutes', "
    f"expires_at = now() - interval '1 second' where id = '{msg['id']}'")
status, _ = http("GET", f"/storage/v1/object/authenticated/videos/{PATH}", token=TB)
check(status != 200, f"vidéo expirée : téléchargement refusé immédiatement ({status})")
sql("select private.purge_expired()")
check(purge_and_wait("videos", PATH), "vidéo expirée effacée du stockage par media-purge")
check(count("videos", f"{PATH}.jpg") == 0, "… avec son aperçu")
print("Test bout à bout des vidéos : OK")
