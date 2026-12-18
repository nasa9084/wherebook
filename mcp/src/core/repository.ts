import { decodeBackup, monthOfFileName, type Point } from "./format";
import { utcMonthsBetween } from "./time";
import type { BackupStore, StoredFile } from "../storage/types";

export interface MonthFile {
  /** `YYYY-MM`: a UTC month (a month of the phone's local time in files written by the app up to 1.2) */
  month: string;
  file: StoredFile;
}

interface CachedMonth {
  version: string;
  points: Point[];
}

export interface RepositoryOptions {
  /** How long the file list is reused before asking the store again */
  listTtlMs?: number;
  /** How many decoded months are kept in memory */
  maxCachedMonths?: number;
}

/** Reads the monthly backup files from a store, with a small in-memory cache */
export class LocationRepository {
  private listCache?: { at: number; months: MonthFile[] };
  private listing?: Promise<MonthFile[]>;
  private readonly monthCache = new Map<string, CachedMonth>();
  private readonly listTtlMs: number;
  private readonly maxCachedMonths: number;

  constructor(
    readonly store: BackupStore,
    options: RepositoryOptions = {},
  ) {
    this.listTtlMs = options.listTtlMs ?? 60_000;
    this.maxCachedMonths = options.maxCachedMonths ?? 36;
  }

  /** The monthly files, oldest first. If a month has both `.json` and `.json.gz`, the gzip one wins */
  async months(): Promise<MonthFile[]> {
    if (this.listCache && Date.now() - this.listCache.at < this.listTtlMs) return this.listCache.months;
    this.listing ??= this.store
      .list()
      .then((files) => {
        const byMonth = new Map<string, StoredFile>();
        for (const file of files) {
          const month = monthOfFileName(file.name);
          if (!month) continue;
          const existing = byMonth.get(month);
          if (!existing || file.name.endsWith(".gz")) byMonth.set(month, file);
        }
        const months = [...byMonth.entries()]
          .map(([month, file]) => ({ month, file }))
          .sort((a, b) => a.month.localeCompare(b.month));
        this.listCache = { at: Date.now(), months };
        return months;
      })
      .finally(() => {
        this.listing = undefined;
      });
    return this.listing;
  }

  async pointsOfMonth(entry: MonthFile): Promise<Point[]> {
    const cached = this.monthCache.get(entry.month);
    if (cached && cached.version === entry.file.version) {
      // Refresh its place in the LRU order
      this.monthCache.delete(entry.month);
      this.monthCache.set(entry.month, cached);
      return cached.points;
    }
    const points = await decodeBackup(await this.store.read(entry.file));
    points.sort((a, b) => a.t - b.t);
    this.monthCache.set(entry.month, { version: entry.file.version, points });
    while (this.monthCache.size > this.maxCachedMonths) {
      this.monthCache.delete(this.monthCache.keys().next().value!);
    }
    return points;
  }

  /**
   * Points with `startMs <= t < endMs`, sorted by time, without duplicates. Files are split by the
   * phone's local month up to app version 1.2 (by UTC month since), so the months on either side are read too when the range touches them
   */
  async points(startMs: number, endMs: number): Promise<Point[]> {
    if (endMs <= startMs) return [];
    const margin = 15 * 3_600_000; // more than any UTC offset
    const wanted = new Set(utcMonthsBetween(startMs - margin, endMs + margin));
    const entries = (await this.months()).filter((m) => wanted.has(m.month));
    const months = await Promise.all(entries.map((m) => this.pointsOfMonth(m)));
    const result: Point[] = [];
    for (const points of months) {
      for (const p of points) if (p.t >= startMs && p.t < endMs) result.push(p);
    }
    result.sort((a, b) => a.t - b.t);
    return dedupe(result);
  }

  /** Every point in every file (for searches over all time) */
  async allPoints(): Promise<Point[]> {
    const months = await Promise.all((await this.months()).map((m) => this.pointsOfMonth(m)));
    const result = months.flat();
    result.sort((a, b) => a.t - b.t);
    return dedupe(result);
  }
}

/** Points with the same millisecond are the same record (as the app's import treats them) */
function dedupe(points: Point[]): Point[] {
  const result: Point[] = [];
  for (const p of points) if (result.length === 0 || result[result.length - 1]!.t !== p.t) result.push(p);
  return result;
}
