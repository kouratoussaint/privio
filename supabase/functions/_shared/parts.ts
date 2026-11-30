// Envoi par morceaux (lots 7.5 et 7.6) : vidéos et documents arrivent en morceaux d'1 Mio au
// plus, déposés dans le compartiment privé « video-parts » (illisible par les téléphones),
// puis réassemblés et vérifiés par la fonction avant le dépôt final.

import { ApiError, serviceHeaders, SUPABASE_URL } from "./supabase.ts";

export const PART_BYTES = 1048576;
export const PARTS_BUCKET = "video-parts";

export const partName = (path: string, i: number) => `${path}/${i}`;

/** Morceau i, ou null s'il n'est pas arrivé. */
export async function readPart(path: string, i: number): Promise<Uint8Array | null> {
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

/** Efface les morceaux d'un envoi (sans erreur s'ils sont déjà absents). */
export async function removeParts(path: string, count: number): Promise<void> {
  const names = Array.from({ length: count }, (_, i) => partName(path, i));
  const res = await fetch(`${SUPABASE_URL}/storage/v1/object/${PARTS_BUCKET}`, {
    method: "DELETE",
    headers: { ...serviceHeaders(), "Content-Type": "application/json" },
    body: JSON.stringify({ prefixes: names }),
  });
  await res.body?.cancel();
}

export function concat(parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.byteLength, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.byteLength;
  }
  return out;
}

/** Réassemble les morceaux 0 … count-1 ; renvoie ceux qui manquent, ou « trop lourd ». */
export async function assemble(
  path: string,
  count: number,
  maxBytes: number,
): Promise<{ bytes: Uint8Array } | { missing: number[] } | { tooLarge: true }> {
  const chunks: Uint8Array[] = [];
  const missing: number[] = [];
  let total = 0;
  for (let i = 0; i < count; i++) {
    const part = await readPart(path, i);
    if (part === null) {
      missing.push(i);
      continue;
    }
    total += part.byteLength;
    if (total > maxBytes) return { tooLarge: true };
    chunks.push(part);
  }
  if (missing.length > 0) return { missing };
  return { bytes: concat(chunks) };
}
