/**
 * The Wherebook backup format: the same JSON (optionally gzipped) that the app writes for a manual
 * export and for each monthly automatic backup file (`YYYY-MM.json.gz`). See
 * `Sources/Wherebook/LocationBackup.swift` in the app.
 */

export interface Point {
  /** Unix time in milliseconds */
  t: number;
  lat: number;
  lon: number;
  /** Horizontal accuracy in metres */
  acc: number;
  /** Recorded while the app was not open */
  bg: boolean;
}

interface RawPoint {
  t: unknown;
  lat: unknown;
  lon: unknown;
  acc: unknown;
  bg?: unknown;
}

/** Monthly backup file name, e.g. `2026-12.json.gz`. The month is in UTC (in the phone's local time in files written by the app up to 1.2) */
const MONTHLY_FILE = /^(\d{4})-(\d{2})\.json(\.gz)?$/;

/** The month (`YYYY-MM`) a backup file holds, or undefined if the name is not a monthly backup */
export function monthOfFileName(name: string): string | undefined {
  const base = name.slice(name.lastIndexOf("/") + 1);
  const match = MONTHLY_FILE.exec(base);
  if (!match) return undefined;
  const month = Number(match[2]);
  if (month < 1 || month > 12) return undefined;
  return `${match[1]}-${match[2]}`;
}

/** Largest size a file may decompress to; stops a small crafted file from expanding without bound */
export const MAX_EXPANDED_BYTES = 256 * 1024 * 1024;

export async function decodeBackup(data: Uint8Array): Promise<Point[]> {
  const isGzip = data.length >= 2 && data[0] === 0x1f && data[1] === 0x8b;
  const bytes = isGzip ? await gunzip(data) : data;
  let json: unknown;
  try {
    json = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new Error("not a Wherebook backup (invalid JSON)");
  }
  const points = (json as { points?: unknown })?.points;
  if (!Array.isArray(points)) throw new Error("not a Wherebook backup (no points)");
  const result: Point[] = [];
  for (const raw of points as RawPoint[]) {
    const point = toPoint(raw);
    if (point) result.push(point);
  }
  return result;
}

/** Same sanity checks as `LocationBackup.isValid` in the app */
function toPoint(raw: RawPoint): Point | undefined {
  if (typeof raw !== "object" || raw === null) return undefined;
  const { t, lat, lon, acc } = raw;
  if (typeof t !== "number" || typeof lat !== "number" || typeof lon !== "number" || typeof acc !== "number") {
    return undefined;
  }
  const isTime = Number.isFinite(t) && t > 946_684_800 && t < 4_102_444_800;
  const isPlace = Number.isFinite(lat) && Number.isFinite(lon) && Math.abs(lat) <= 90 && Math.abs(lon) <= 180;
  const isAccuracy = Number.isFinite(acc) && acc > -10 && acc < 10_000_000;
  if (!isTime || !isPlace || !isAccuracy) return undefined;
  return { t: Math.round(t * 1000), lat, lon, acc, bg: raw.bg === true };
}

async function gunzip(data: Uint8Array): Promise<Uint8Array> {
  const stream = new Response(data.slice()).body!.pipeThrough(new DecompressionStream("gzip"));
  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > MAX_EXPANDED_BYTES) {
        await reader.cancel();
        throw new Error("backup file is too large when decompressed");
      }
      chunks.push(value);
    }
  } catch (error) {
    if (error instanceof Error && error.message.includes("too large")) throw error;
    throw new Error("not a Wherebook backup (broken gzip)");
  }
  const result = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    result.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return result;
}
