// PRIVIO — effacement physique des fichiers médias (lot 3.1).
//
// Appelée chaque minute par la base (pg_cron + pg_net) quand des fichiers attendent
// d'être effacés : vocaux expirés, supprimés pour tous, réservations abandonnées.
// Les fichiers sont déjà illisibles (politique Storage) ; ici on libère le stockage par
// l'API Storage, seule méthode qui efface réellement l'objet.
//
// En-tête x-privio-purge : jeton aléatoire créé par la migration et vérifié par la base.
// Sans jeton, la fonction se contente de déclarer son adresse (appel après déploiement).

import {
  ApiError,
  json,
  registerEndpoint,
  rpc,
  serviceHeaders,
  SUPABASE_URL,
} from "../_shared/supabase.ts";

/** Morceaux d'envoi restés en place (envoi abandonné) : 32 au plus par vidéo. */
async function removeVideoParts(paths: string[]): Promise<boolean> {
  const names = paths.flatMap((p) => Array.from({ length: 32 }, (_, i) => `${p}/${i}`));
  for (let i = 0; i < names.length; i += 800) {
    const res = await fetch(`${SUPABASE_URL}/storage/v1/object/video-parts`, {
      method: "DELETE",
      headers: { ...serviceHeaders(), "Content-Type": "application/json" },
      body: JSON.stringify({ prefixes: names.slice(i, i + 800) }),
    });
    await res.body?.cancel();
    if (!res.ok) return false;
  }
  return true;
}

interface Claimed {
  bucket: string;
  path: string;
}

Deno.serve(async (req) => {
  await registerEndpoint();
  const token = req.headers.get("x-privio-purge");
  if (!token) return json(200, { registered: true });

  let removed = 0;
  try {
    for (let round = 0; round < 5; round++) {
      const batch = await rpc<Claimed[]>(
        "media_purge_claim",
        { p_token: token, p_limit: 100 },
        serviceHeaders(),
      );
      if (batch.length === 0) break;
      const byBucket = new Map<string, string[]>();
      for (const c of batch) byBucket.set(c.bucket, [...(byBucket.get(c.bucket) ?? []), c.path]);
      for (const [bucket, paths] of byBucket) {
        // Un objet déjà absent n'est pas une erreur : l'effacement est idempotent.
        // Lot 7.5 : une vidéo part avec son aperçu (« .jpg ») et ses morceaux d'envoi.
        const names = bucket === "videos" ? [...paths, ...paths.map((p) => `${p}.jpg`)] : paths;
        const res = await fetch(`${SUPABASE_URL}/storage/v1/object/${bucket}`, {
          method: "DELETE",
          headers: { ...serviceHeaders(), "Content-Type": "application/json" },
          body: JSON.stringify({ prefixes: names }),
        });
        await res.body?.cancel();
        // Lot 7.6 : un document abandonné en cours d'envoi laisse aussi des morceaux.
        if (res.ok && (bucket === "videos" || bucket === "documents") && !await removeVideoParts(paths)) {
          return json(502, { error: "STORAGE_UNAVAILABLE", removed });
        }
        if (!res.ok) {
          // Les fichiers restent réservés 5 minutes, puis repartent dans un lot.
          return json(502, { error: "STORAGE_UNAVAILABLE", removed });
        }
        removed += await rpc<number>(
          "media_purge_complete",
          { p_token: token, p_paths: paths },
          serviceHeaders(),
        );
      }
    }
  } catch (e) {
    if (e instanceof ApiError) return json(e.code === "AUTH_REQUIRED" ? 401 : 500, { error: e.code });
    return json(500, { error: "UNKNOWN" });
  }
  return json(200, { removed });
});
