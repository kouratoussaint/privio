// PRIVIO — envoi d'une vidéo (lot 7.5).
//
// Trois étapes, toutes avec le jeton de l'utilisateur :
//
// POST /functions/v1/video-send?step=start&conversation_id=…&client_msg_id=…&bytes=…
//   Réservation ET débit du quota du jour (2 vidéos par défaut), taille annoncée contrôlée
//   d'abord. Idempotent par client_msg_id. Réponse : { state, remaining } ou, si la vidéo est
//   déjà publiée, le message.
//
// POST /functions/v1/video-send?step=part&client_msg_id=…&index=N      Corps : morceau ≤ 1 Mio
//   Morceau N (à partir de 0) déposé dans le compartiment privé « video-parts ». Un morceau
//   perdu se renvoie seul ; un renvoi remplace le précédent.
//
// POST /functions/v1/video-send?step=finish&conversation_id=…&client_msg_id=…&parts=N
//      [&caption=…][&reply_to_id=…][&ttl_seconds=…]                  Corps : aperçu JPEG
//   Réassemblage, VÉRIFICATION (MP4 H.264 + AAC, durée, dimensions et taille réelles) et
//   NETTOYAGE (position, dates, textes retirés), dépôt dans le compartiment privé « videos »
//   avec l'aperçu nettoyé, validation (service) puis publication. Fichier refusé → réservation
//   libérée et vidéo remboursée. Idempotent : un renvoi renvoie le même message.

import { cleanJpeg } from "../_shared/jpeg.ts";
import { MediaError } from "../_shared/mp4.ts";
import { cleanVideo } from "../_shared/mp4video.ts";
import {
  ApiError,
  json,
  registerEndpoint,
  rpc,
  serviceHeaders,
  SUPABASE_URL,
  uploadObject,
  userHeaders,
} from "../_shared/supabase.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const PART_BYTES = 1048576;
const THUMB_MAX_BYTES = 204800;
const THUMB_MAX_SIDE = 640;
const PARTS_BUCKET = "video-parts";

const STATUS: Record<string, number> = {
  AUTH_REQUIRED: 401,
  NOT_MEMBER: 403,
  BLOCKED: 403,
  FEATURE_DISABLED: 403,
  POSTING_RESTRICTED: 403,
  GROUP_CLOSED: 403,
  VIDEO_QUOTA_REACHED: 429,
  RATE_LIMITED: 429,
  MEDIA_TOO_LARGE: 413,
  MEDIA_INVALID: 422,
  VIDEO_TOO_LONG: 422,
  BODY_INVALID: 422,
  TTL_INVALID: 422,
  REPLY_NOT_FOUND: 422,
  IDEMPOTENCY_CONFLICT: 409,
  MEDIA_NOT_FOUND: 409,
  MEDIA_INCOMPLETE: 409,
};

const fail = (code: string, extra: Record<string, unknown> = {}) =>
  json(STATUS[code] ?? 500, { error: code, ...extra });

interface Prepared {
  path: string | null;
  state: string;
  message_id: string | null;
  remaining: number | null;
}

interface Limits {
  max_bytes: number;
  max_seconds: number;
  max_dimension: number;
}

const partName = (path: string, i: number) => `${path}/${i}`;

async function readPart(path: string, i: number): Promise<Uint8Array | null> {
  const res = await fetch(
    `${SUPABASE_URL}/storage/v1/object/${PARTS_BUCKET}/${partName(path, i)}`,
    { headers: serviceHeaders() },
  );
  if (res.status === 400 || res.status === 404) {
    await res.body?.cancel();
    return null;
  }
  if (!res.ok) {
    await res.body?.cancel();
    throw new ApiError("STORAGE_UNAVAILABLE", 503);
  }
  return new Uint8Array(await res.arrayBuffer());
}

/** Efface les morceaux d'une vidéo (sans erreur s'ils sont déjà absents). */
export async function removeParts(path: string, count: number): Promise<void> {
  const names = Array.from({ length: count }, (_, i) => partName(path, i));
  const res = await fetch(`${SUPABASE_URL}/storage/v1/object/${PARTS_BUCKET}`, {
    method: "DELETE",
    headers: { ...serviceHeaders(), "Content-Type": "application/json" },
    body: JSON.stringify({ prefixes: names }),
  });
  await res.body?.cancel();
}

function concat(parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.byteLength, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.byteLength;
  }
  return out;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "METHOD_NOT_ALLOWED" });
  await registerEndpoint();
  if (!(req.headers.get("Authorization") ?? "").startsWith("Bearer ")) return fail("AUTH_REQUIRED");

  const q = new URL(req.url).searchParams;
  const step = q.get("step");
  const conversationId = q.get("conversation_id") ?? "";
  const clientMsgId = q.get("client_msg_id") ?? "";
  if (!UUID.test(clientMsgId)) return fail("BODY_INVALID");
  const user = userHeaders(req);

  try {
    // ---------------------------------------------------------------- morceau
    if (step === "part") {
      const index = Number(q.get("index"));
      const length = Number(req.headers.get("Content-Length") ?? "0");
      if (!Number.isInteger(index) || index < 0 || length > PART_BYTES) {
        return fail(length > PART_BYTES ? "MEDIA_TOO_LARGE" : "BODY_INVALID");
      }
      const path = await rpc<string>("video_upload_target", { p_client_msg_id: clientMsgId }, user);
      const limits = await rpc<Limits>("video_limits", {}, serviceHeaders());
      if (index >= Math.ceil(limits.max_bytes / PART_BYTES)) return fail("MEDIA_TOO_LARGE");
      const bytes = new Uint8Array(await req.arrayBuffer());
      if (bytes.byteLength === 0) return fail("BODY_INVALID");
      if (bytes.byteLength > PART_BYTES) return fail("MEDIA_TOO_LARGE");
      if (!await uploadObject(PARTS_BUCKET, partName(path, index), bytes, "application/octet-stream")) {
        return json(503, { error: "STORAGE_UNAVAILABLE" });
      }
      return json(200, { index, bytes: bytes.byteLength });
    }

    if (!UUID.test(conversationId)) return fail("BODY_INVALID");

    // ---------------------------------------------------------------- réservation
    if (step === "start") {
      const declared = Number(q.get("bytes"));
      if (!Number.isInteger(declared) || declared < 1) return fail("BODY_INVALID");
      const [prep] = await rpc<Prepared[]>("prepare_video_message", {
        p_conversation_id: conversationId,
        p_client_msg_id: clientMsgId,
        p_bytes: declared,
      }, user);
      if (prep.state === "sent") {
        const rows = await rpc<Record<string, unknown>[]>("send_video_message", {
          p_conversation_id: conversationId,
          p_client_msg_id: clientMsgId,
        }, user);
        return json(200, { state: "sent", message: rows[0] });
      }
      return json(200, { state: prep.state, remaining: prep.remaining });
    }

    if (step !== "finish") return fail("BODY_INVALID");

    // ---------------------------------------------------------------- fin
    const parts = Number(q.get("parts"));
    const replyToId = q.get("reply_to_id");
    const caption = q.get("caption");
    const ttlRaw = q.get("ttl_seconds");
    const ttl = ttlRaw === null ? null : Number(ttlRaw);
    if (
      !Number.isInteger(parts) || parts < 1 ||
      (replyToId !== null && !UUID.test(replyToId)) ||
      (ttl !== null && !Number.isInteger(ttl)) ||
      (caption !== null && caption.length > 4000)
    ) {
      return fail("BODY_INVALID");
    }
    if (Number(req.headers.get("Content-Length") ?? "0") > THUMB_MAX_BYTES) return fail("MEDIA_TOO_LARGE");

    const publish = async () => {
      const rows = await rpc<Record<string, unknown>[]>("send_video_message", {
        p_conversation_id: conversationId,
        p_client_msg_id: clientMsgId,
        p_caption: caption,
        p_reply_to_id: replyToId,
        p_ttl_seconds: ttl,
      }, user);
      return json(200, rows[0]);
    };

    let path: string;
    try {
      path = await rpc<string>("video_upload_target", { p_client_msg_id: clientMsgId }, user);
    } catch (e) {
      // Déjà validée (renvoi après une coupure) : on publie, ou on renvoie le même message.
      if (e instanceof ApiError && e.code === "MEDIA_NOT_FOUND") return await publish();
      throw e;
    }

    const limits = await rpc<Limits>("video_limits", {}, serviceHeaders());
    if (parts > Math.ceil(limits.max_bytes / PART_BYTES)) return fail("MEDIA_TOO_LARGE");
    const thumbRaw = new Uint8Array(await req.arrayBuffer());

    const refuse = async (code: string) => {
      await rpc("release_media_reservation", { p_path: path }, serviceHeaders()).catch(() => {});
      await removeParts(path, parts).catch(() => {});
      return fail(code);
    };

    // 1. Réassemblage (tous les morceaux doivent être là).
    const chunks: Uint8Array[] = [];
    const missing: number[] = [];
    let total = 0;
    for (let i = 0; i < parts; i++) {
      const part = await readPart(path, i);
      if (part === null) {
        missing.push(i);
        continue;
      }
      total += part.byteLength;
      if (total > limits.max_bytes) return await refuse("MEDIA_TOO_LARGE");
      chunks.push(part);
    }
    if (missing.length > 0) return fail("MEDIA_INCOMPLETE", { missing });

    // 2. Vérification et nettoyage de la vidéo et de son aperçu.
    let video;
    let thumb;
    try {
      video = cleanVideo(concat(chunks));
      thumb = cleanJpeg(thumbRaw);
    } catch (e) {
      return await refuse(e instanceof MediaError ? e.code : "MEDIA_INVALID");
    }
    if (thumb.bytes.byteLength > THUMB_MAX_BYTES || Math.max(thumb.width, thumb.height) > THUMB_MAX_SIDE) {
      return await refuse("MEDIA_INVALID");
    }
    if (video.durationMs > limits.max_seconds * 1000 + 1000) return await refuse("VIDEO_TOO_LONG");
    if (Math.max(video.codedWidth, video.codedHeight) > limits.max_dimension) return await refuse("MEDIA_INVALID");
    if (video.bytes.byteLength > limits.max_bytes) return await refuse("MEDIA_TOO_LARGE");

    // 3. Dépôt privé des fichiers NETTOYÉS (l'aperçu d'abord : la vidéo validée en a un).
    if (
      !await uploadObject("videos", `${path}.jpg`, thumb.bytes, "image/jpeg") ||
      !await uploadObject("videos", path, video.bytes, "video/mp4")
    ) {
      return json(503, { error: "STORAGE_UNAVAILABLE" });
    }

    // 4. Validation (service) puis publication (utilisateur) ; morceaux effacés.
    await rpc("commit_video_upload", {
      p_path: path,
      p_duration_ms: video.durationMs,
      p_width: video.width,
      p_height: video.height,
      p_bytes: video.bytes.byteLength,
    }, serviceHeaders());
    await removeParts(path, parts).catch(() => {});
    return await publish();
  } catch (e) {
    const code = e instanceof MediaError || e instanceof ApiError
      ? e.code
      : e instanceof RangeError
      ? "MEDIA_INVALID"
      : "UNKNOWN";
    if (code === "STORAGE_UNAVAILABLE") return json(503, { error: code });
    return code === "UNKNOWN" ? json(500, { error: code }) : fail(code);
  }
});
