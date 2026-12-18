import { crc32, deflateRawSync } from "node:zlib";
import type { BackupStore, StoredFile } from "../src/storage/types";

/** gzip exactly as the app writes it (LocationBackup.gzip): a fixed header, raw deflate, CRC32 and size */
export function appGzip(data: Uint8Array): Uint8Array {
  const deflated = deflateRawSync(data);
  const out = new Uint8Array(10 + deflated.length + 8);
  out.set([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03]);
  out.set(deflated, 10);
  const view = new DataView(out.buffer);
  view.setUint32(10 + deflated.length, crc32(data), true);
  view.setUint32(14 + deflated.length, data.length, true);
  return out;
}

export interface RawPoint {
  t: number;
  lat: number;
  lon: number;
  acc: number;
  bg: boolean;
}

export function backupFile(points: RawPoint[], gzip = true): Uint8Array {
  const json = new TextEncoder().encode(JSON.stringify({ version: 1, exportedAt: 1_765_000_000, points }));
  return gzip ? appGzip(json) : json;
}

export class MemoryStore implements BackupStore {
  readonly kind = "memory";
  readonly description = "memory";
  reads = 0;
  constructor(readonly files: Map<string, Uint8Array>) {}
  async list(): Promise<StoredFile[]> {
    return [...this.files.entries()].map(([name, data]) => ({ id: name, name, size: data.length, version: String(data.length) }));
  }
  async read(file: StoredFile): Promise<Uint8Array> {
    this.reads += 1;
    return this.files.get(file.id)!;
  }
}

/** Seconds since 1970 for a time in Japan (UTC+9) */
export function jst(y: number, m: number, d: number, h = 0, min = 0): number {
  return Date.UTC(y, m - 1, d, h - 9, min) / 1000;
}
