// PRIVIO — envoi d'un document PDF (lot 7.6).
//
// Trois étapes, toutes avec le jeton de l'utilisateur (comme les vidéos, lot 7.5) :
//
// POST /functions/v1/document-send?step=start&conversation_id=…&client_msg_id=…&bytes=…
//   Réservation ET débit du quota du jour (5 documents par défaut), taille annoncée contrôlée
//   d'abord. Idempotent par client_msg_id.
//
// POST /functions/v1/document-send?step=part&client_msg_id=…&index=N   Corps : morceau ≤ 1 Mio
//
// POST /functions/v1/document-send?step=finish&conversation_id=…&client_msg_id=…&parts=N
//      &name=…[&reply_to_id=…][&ttl_seconds=…]
//   Réassemblage, VÉRIFICATION (PDF complet, non protégé, taille réelle), dépôt dans le
//   compartiment privé « documents », validation (service) puis publication avec le nom du
//   document. Fichier refusé → réservation libérée et document remboursé.

import { MediaError } from "../_shared/mp4.ts";
import { assemble, PART_BYTES, PARTS_BUCKET, partName, removeParts } from "../_shared/parts.ts";
import { checkPdf } from "../_shared/pdf.ts";
import {
  ApiError,
  json,
  registerEndpoint,
  rpc,
  serviceHeaders,
  uploadObject,
  userHeaders,
} from "../_shared/supabase.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const STATUS: Record<string, number> = {
  AUTH_REQUIRED: 401,
  NOT_MEMBER: 403,
  BLOCKED: 403,
  FEATURE_DISABLED: 403,
  POSTING_RESTRICTED: 403,
  GROUP_CLOSED: 403,
  DOCUMENT_QUOTA_REACHED: 429,
  RATE_LIMITED: 429,
  MEDIA_TOO_LARGE: 413,
  MEDIA_INVALID: 422,
  DOCUMENT_PROTECTED: 422,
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
      const path = await rpc<string>("document_upload_target", { p_client_msg_id: clientMsgId }, user);
      const limits = await rpc<{ max_bytes: number }>("document_limits", {}, serviceHeaders());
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
      const [prep] = await rpc<Prepared[]>("prepare_document_message", {
        p_conversation_id: conversationId,
        p_client_msg_id: clientMsgId,
        p_bytes: declared,
      }, user);
      if (prep.state === "sent") {
        const rows = await rpc<Record<string, unknown>[]>("send_document_message", {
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
    const name = q.get("name");
    const replyToId = q.get("reply_to_id");
    const ttlRaw = q.get("ttl_seconds");
    const ttl = ttlRaw === null ? null : Number(ttlRaw);
    if (
      !Number.isInteger(parts) || parts < 1 || name === null || name.length > 400 ||
      (replyToId !== null && !UUID.test(replyToId)) ||
      (ttl !== null && !Number.isInteger(ttl))
    ) {
      return fail("BODY_INVALID");
    }

    // Nom vérifié avant tout (le serveur le revérifie à la publication) : un nom refusé
    // laisse la réservation et les morceaux en place pour un nouvel essai.
    const trimmed = name.trim();
    // deno-lint-ignore no-control-regex
    if (trimmed.length === 0 || trimmed.length > 120 || /[\u0000-\u001f\u007f]/.test(trimmed)) {
      return fail("BODY_INVALID");
    }

    const publish = async () => {
      const rows = await rpc<Record<string, unknown>[]>("send_document_message", {
        p_conversation_id: conversationId,
        p_client_msg_id: clientMsgId,
        p_name: name,
        p_reply_to_id: replyToId,
        p_ttl_seconds: ttl,
      }, user);
      return json(200, rows[0]);
    };

    let path: string;
    try {
      path = await rpc<string>("document_upload_target", { p_client_msg_id: clientMsgId }, user);
    } catch (e) {
      // Déjà validé (renvoi après une coupure) : on publie, ou on renvoie le même message.
      if (e instanceof ApiError && e.code === "MEDIA_NOT_FOUND") return await publish();
      throw e;
    }

    const limits = await rpc<{ max_bytes: number }>("document_limits", {}, serviceHeaders());
    if (parts > Math.ceil(limits.max_bytes / PART_BYTES)) return fail("MEDIA_TOO_LARGE");
    const refuse = async (code: string) => {
      await rpc("release_media_reservation", { p_path: path }, serviceHeaders()).catch(() => {});
      await removeParts(path, parts).catch(() => {});
      return fail(code);
    };

    const whole = await assemble(path, parts, limits.max_bytes);
    if ("tooLarge" in whole) return await refuse("MEDIA_TOO_LARGE");
    if ("missing" in whole) return fail("MEDIA_INCOMPLETE", { missing: whole.missing });
    try {
      checkPdf(whole.bytes);
    } catch (e) {
      return await refuse(e instanceof MediaError ? e.code : "MEDIA_INVALID");
    }

    if (!await uploadObject("documents", path, whole.bytes, "application/pdf")) {
      return json(503, { error: "STORAGE_UNAVAILABLE" });
    }
    await rpc("commit_document_upload", { p_path: path, p_bytes: whole.bytes.byteLength }, serviceHeaders());
    await removeParts(path, parts).catch(() => {});
    return await publish();
  } catch (e) {
    const code = e instanceof MediaError || e instanceof ApiError ? e.code : "UNKNOWN";
    if (code === "STORAGE_UNAVAILABLE") return json(503, { error: code });
    return code === "UNKNOWN" ? json(500, { error: code }) : fail(code);
  }
});
