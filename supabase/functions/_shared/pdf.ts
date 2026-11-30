// Vérification d'un document PDF (lot 7.6), sans l'interpréter.
//
// Le document n'est lu que DANS Privio, par le lecteur intégré à Android (rendu des pages en
// images : ni script, ni formulaire, ni lien exécuté). On exige ici :
//   * l'en-tête « %PDF-1.x » ou « %PDF-2.0 » au tout début du fichier ;
//   * la marque de fin « %%EOF » dans les 2 derniers Kio (fichier complet) ;
//   * aucun chiffrement (« /Encrypt ») : un document protégé par mot de passe ne pourrait pas
//     être affiché ; il est refusé avant d'être décompté.
// Limite connue : les informations du document (auteur, logiciel…) sont conservées.

import { MediaError } from "./mp4.ts";

const latin1 = new TextDecoder("latin1");

export function checkPdf(bytes: Uint8Array): void {
  if (bytes.byteLength < 64) throw new MediaError("MEDIA_INVALID");
  const head = latin1.decode(bytes.subarray(0, 16));
  if (!/^%PDF-(1\.[0-7]|2\.0)/.test(head)) throw new MediaError("MEDIA_INVALID");
  const tail = latin1.decode(bytes.subarray(Math.max(0, bytes.byteLength - 2048)));
  if (!tail.includes("%%EOF")) throw new MediaError("MEDIA_INVALID");
  // Parcours par blocs (le document peut faire 20 Mio) avec recouvrement pour les coupures.
  const step = 1 << 20;
  for (let at = 0; at < bytes.byteLength; at += step) {
    const text = latin1.decode(bytes.subarray(at, Math.min(bytes.byteLength, at + step + 16)));
    if (/\/Encrypt[\s/<\[0-9]/.test(text)) throw new MediaError("DOCUMENT_PROTECTED");
  }
}
