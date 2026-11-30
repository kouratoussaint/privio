// Vérification et NETTOYAGE d'une vidéo MP4 (lot 7.5), sans la décoder.
//
// Exigences : boîte ftyp en tête, un seul moov, au moins un mdat, pas de fragments (moof,
// mvex) ; exactement UNE piste image en H.264 (stsd « avc1 » ou « avc3 ») et au plus UNE
// piste son en AAC (« mp4a ») ; aucune autre piste (sous-titres, données…).
//
// Durée retenue : la PLUS LONGUE de l'en-tête du film (mvhd), des en-têtes de piste (mdhd) et
// des tables d'échantillons (stts), comme pour les vocaux : des en-têtes qui « mentent » ne
// suffisent pas à faire passer une vidéo trop longue.
//
// Nettoyage : le fichier est RÉÉCRIT « ftyp + moov + mdat » ; sont retirées toutes les boîtes
// de métadonnées (udta : position GPS « ©xyz », appareil, titre… ; meta, uuid, free, skip),
// et les dates de création et de modification (mvhd, tkhd, mdhd) sont mises à zéro. Les
// positions des échantillons (stco, co64) sont recalculées pour la nouvelle disposition ;
// le moov placé en tête permet en plus de commencer la lecture plus tôt.

import {
  type Box,
  children,
  invalid,
  MediaError,
  need,
  only,
  readBoxes,
  timeHeader,
  toMs,
} from "./mp4.ts";

/** Boîtes retirées partout (métadonnées et remplissage). */
const DROPPED = new Set(["udta", "meta", "uuid", "free", "skip", "wide", "pdin"]);
/** Boîtes dont on parcourt le contenu pour le nettoyer. */
const CONTAINERS = new Set(["moov", "trak", "edts", "mdia", "minf", "dinf", "stbl"]);
/** Boîtes « en-tête de temps » dont les dates sont effacées. */
const TIMED = new Set(["mvhd", "tkhd", "mdhd"]);

export interface VideoInfo {
  /** Fichier nettoyé. */
  bytes: Uint8Array;
  durationMs: number;
  /** Dimensions d'affichage (rotation de la piste appliquée). */
  width: number;
  height: number;
  /** Dimensions de l'image codée (plus grand côté contrôlé). */
  codedWidth: number;
  codedHeight: number;
  hasAudio: boolean;
}

const fourcc = (v: DataView, at: number) =>
  String.fromCharCode(v.getUint8(at), v.getUint8(at + 1), v.getUint8(at + 2), v.getUint8(at + 3));

function handlerOf(v: DataView, mdiaKids: Box[]): string {
  const hdlr = only(mdiaKids, "hdlr");
  need(v, hdlr, 12);
  return fourcc(v, hdlr.body + 8);
}

/** Première entrée de stsd : son type (codec) et sa position. */
function sampleEntry(v: DataView, stblKids: Box[]): { codec: string; at: number; end: number } {
  const stsd = only(stblKids, "stsd");
  need(v, stsd, 16);
  if (v.getUint32(stsd.body + 4) !== 1) throw invalid();
  const at = stsd.body + 8;
  const size = v.getUint32(at);
  if (size < 8 || at + size > stsd.end) throw invalid();
  return { codec: fourcc(v, at + 4), at, end: at + size };
}

function sttsUnits(v: DataView, stblKids: Box[]): number {
  const stts = only(stblKids, "stts");
  need(v, stts, 8);
  const entries = v.getUint32(stts.body + 4);
  need(v, stts, 8 + entries * 8);
  let units = 0;
  for (let i = 0; i < entries; i++) {
    const at = stts.body + 8 + i * 8;
    units += v.getUint32(at) * v.getUint32(at + 4);
  }
  if (units <= 0) throw invalid();
  return units;
}

/** Rotation de 90° ou 270° indiquée par la matrice de tkhd (largeur et hauteur échangées). */
function tkhdRotated(v: DataView, tkhd: Box): boolean {
  need(v, tkhd, 4);
  const version = v.getUint8(tkhd.body);
  const matrix = tkhd.body + (version === 1 ? 52 : 40);
  need(v, tkhd, matrix - tkhd.body + 36);
  const a = v.getInt32(matrix);
  const b = v.getInt32(matrix + 4);
  return a === 0 && Math.abs(b) === 0x10000;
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

function header(size: number, type: string): Uint8Array {
  const h = new Uint8Array(8);
  new DataView(h.buffer).setUint32(0, size);
  for (let i = 0; i < 4; i++) h[4 + i] = type.charCodeAt(i);
  return h;
}

/** Recopie une boîte du moov sans ses métadonnées. */
function rebuild(src: Uint8Array, v: DataView, box: Box): Uint8Array {
  if (!CONTAINERS.has(box.type)) {
    const raw = src.slice(box.start, box.end);
    if (TIMED.has(box.type)) {
      // Dates de création et de modification effacées (version 0 : 2 × 4 octets ; 1 : 2 × 8).
      const body = box.body - box.start;
      const version = raw[body];
      raw.fill(0, body + 4, body + 4 + (version === 1 ? 16 : 8));
    }
    return raw;
  }
  const kids = children(v, box).filter((k) => !DROPPED.has(k.type)).map((k) => rebuild(src, v, k));
  const size = 8 + kids.reduce((n, k) => n + k.byteLength, 0);
  return concat([header(size, box.type), ...kids]);
}

/** Chaque boîte stco / co64 du moov reconstruit, pour recalculer les positions. */
function chunkTables(v: DataView, moov: Box): Box[] {
  const out: Box[] = [];
  for (const trak of children(v, moov).filter((b) => b.type === "trak")) {
    const mdia = only(children(v, trak), "mdia");
    const stbl = only(children(v, only(children(v, mdia), "minf")), "stbl");
    out.push(...children(v, stbl).filter((b) => b.type === "stco" || b.type === "co64"));
  }
  return out;
}

export function cleanVideo(input: Uint8Array): VideoInfo {
  const v = new DataView(input.buffer, input.byteOffset, input.byteLength);
  const top = readBoxes(v, 0, input.byteLength);
  if (top.length === 0 || top[0].type !== "ftyp") throw invalid();
  for (const b of top.slice(1)) {
    if (b.type !== "moov" && b.type !== "mdat" && !DROPPED.has(b.type)) throw invalid();
  }
  const moov = only(top, "moov");
  const mdats = top.filter((b) => b.type === "mdat");
  if (mdats.length === 0) throw invalid();
  const moovKids = children(v, moov);
  if (moovKids.some((b) => b.type === "mvex")) throw invalid();

  // 1. Mesure et contrôle des pistes.
  const mvhd = timeHeader(v, only(moovKids, "mvhd"));
  let longest = toMs(mvhd.duration, mvhd.timescale);
  let video = 0;
  let audio = 0;
  let width = 0;
  let height = 0;
  let codedWidth = 0;
  let codedHeight = 0;
  for (const trak of moovKids.filter((b) => b.type === "trak")) {
    const trakKids = children(v, trak);
    const mdiaKids = children(v, only(trakKids, "mdia"));
    const handler = handlerOf(v, mdiaKids);
    const mdhd = timeHeader(v, only(mdiaKids, "mdhd"));
    longest = Math.max(longest, toMs(mdhd.duration, mdhd.timescale));
    const stblKids = children(v, only(children(v, only(mdiaKids, "minf")), "stbl"));
    const entry = sampleEntry(v, stblKids);
    longest = Math.max(longest, toMs(sttsUnits(v, stblKids), mdhd.timescale));
    if (handler === "vide") {
      if (entry.codec !== "avc1" && entry.codec !== "avc3") throw invalid();
      // VisualSampleEntry : 8 (en-tête) + 8 + 16 octets, puis largeur et hauteur (16 bits).
      if (entry.at + 36 > entry.end) throw invalid();
      codedWidth = v.getUint16(entry.at + 32);
      codedHeight = v.getUint16(entry.at + 34);
      if (codedWidth < 1 || codedHeight < 1) throw invalid();
      const rotated = tkhdRotated(v, only(trakKids, "tkhd"));
      width = rotated ? codedHeight : codedWidth;
      height = rotated ? codedWidth : codedHeight;
      video++;
    } else if (handler === "soun") {
      if (entry.codec !== "mp4a") throw invalid();
      audio++;
    } else {
      throw invalid();
    }
  }
  if (video !== 1 || audio > 1) throw invalid();

  // 2. Réécriture : ftyp + moov nettoyé + mdat (dans leur ordre d'origine).
  const ftyp = input.slice(top[0].start, top[0].end);
  const cleanMoov = rebuild(input, v, moov);
  const starts: number[] = [];
  let at = ftyp.byteLength + cleanMoov.byteLength;
  for (const m of mdats) {
    starts.push(at);
    at += m.end - m.start;
  }
  const out = concat([ftyp, cleanMoov, ...mdats.map((m) => input.subarray(m.start, m.end))]);

  // 3. Positions des échantillons : décalées vers le nouvel emplacement de leur mdat.
  const ov = new DataView(out.buffer, out.byteOffset, out.byteLength);
  const newMoov: Box = {
    type: "moov",
    start: ftyp.byteLength,
    end: ftyp.byteLength + cleanMoov.byteLength,
    body: ftyp.byteLength + 8,
  };
  const relocate = (offset: number): number => {
    const i = mdats.findIndex((m) => offset >= m.body && offset < m.end);
    if (i < 0) throw invalid();
    return offset - mdats[i].start + starts[i];
  };
  for (const table of chunkTables(ov, newMoov)) {
    need(ov, table, 8);
    const n = ov.getUint32(table.body + 4);
    const wide = table.type === "co64";
    need(ov, table, 8 + n * (wide ? 8 : 4));
    for (let i = 0; i < n; i++) {
      const p = table.body + 8 + i * (wide ? 8 : 4);
      if (wide) {
        const moved = relocate(Number(ov.getBigUint64(p)));
        ov.setBigUint64(p, BigInt(moved));
      } else {
        const moved = relocate(ov.getUint32(p));
        if (moved > 0xffffffff) throw new MediaError("MEDIA_TOO_LARGE");
        ov.setUint32(p, moved);
      }
    }
  }

  return {
    bytes: out,
    durationMs: Math.ceil(longest),
    width,
    height,
    codedWidth,
    codedHeight,
    hasAudio: audio === 1,
  };
}
