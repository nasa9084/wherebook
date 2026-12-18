import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { decodeBackup, monthOfFileName } from "../src/core/format";
import { detectStays, distanceMeters, downsample, findVisits, pathLengthMeters, pointsAround } from "../src/core/geo";
import { LocationRepository } from "../src/core/repository";
import { DEFAULT_VISIT_DAYS, SERVER_VERSION, visitSearchRange } from "../src/core/tools";
import { dayKey, formatTime, parseEndTime, parseTime, utcMonthsBetween } from "../src/core/time";
import { backupFile, jst, MemoryStore } from "./helpers";

const HOME = { lat: 35.681236, lon: 139.767125 };
const OFFICE = { lat: 35.658034, lon: 139.701636 };

describe("format", () => {
  it("reads the app's gzip and plain JSON, dropping invalid points", async () => {
    const points = [
      { t: jst(2026, 12, 1, 8), lat: 35, lon: 139, acc: 10, bg: true },
      { t: 12, lat: 35, lon: 139, acc: 10, bg: false }, // year 1970
      { t: jst(2026, 12, 1, 9), lat: 95, lon: 139, acc: 10, bg: false }, // latitude out of range
    ];
    for (const gzip of [true, false]) {
      const decoded = await decodeBackup(backupFile(points, gzip));
      expect(decoded).toEqual([{ t: points[0]!.t * 1000, lat: 35, lon: 139, acc: 10, bg: true }]);
    }
  });

  it("ignores a visits array from older versions", async () => {
    const data = new TextEncoder().encode(JSON.stringify({ version: 1, exportedAt: 0, points: [], visits: [{}] }));
    expect(await decodeBackup(data)).toEqual([]);
  });

  it("rejects files that are not backups", async () => {
    await expect(decodeBackup(new TextEncoder().encode("{}"))).rejects.toThrow(/no points/);
    await expect(decodeBackup(new Uint8Array([0x1f, 0x8b, 1, 2, 3]))).rejects.toThrow(/gzip/);
  });

  it("recognises monthly file names only", () => {
    expect(monthOfFileName("2026-12.json.gz")).toBe("2026-12");
    expect(monthOfFileName("backups/wherebook/2026-01.json")).toBe("2026-01");
    expect(monthOfFileName("2026-13.json.gz")).toBeUndefined();
    expect(monthOfFileName("wherebook-2026-12-01.json")).toBeUndefined();
  });
});

describe("time", () => {
  const zone = "Asia/Tokyo";
  it("reads dates and local times in the zone, and offsets as given", () => {
    expect(parseTime("2026-12-01", zone)).toBe(Date.UTC(2026, 10, 30, 15));
    expect(parseTime("2026-12-01T09:30", zone)).toBe(Date.UTC(2026, 11, 1, 0, 30));
    expect(parseTime("2026-12-01T09:30:00Z", zone)).toBe(Date.UTC(2026, 11, 1, 9, 30));
    expect(parseEndTime("2026-12-01", zone)).toBe(Date.UTC(2026, 11, 1, 15));
    expect(() => parseTime("yesterday", zone)).toThrow();
  });

  it("handles daylight saving time", () => {
    // New York switched to EDT at 2026-03-08 02:00 local
    expect(parseTime("2026-03-08T12:00", "America/New_York")).toBe(Date.UTC(2026, 2, 8, 16));
    expect(parseEndTime("2026-03-08", "America/New_York")).toBe(Date.UTC(2026, 2, 9, 4));
  });

  it("formats with the offset", () => {
    expect(formatTime(Date.UTC(2026, 11, 1, 0, 30), zone)).toBe("2026-12-01T09:30:00+09:00");
    expect(dayKey(Date.UTC(2026, 10, 30, 15), zone)).toBe("2026-12-01");
    expect(utcMonthsBetween(Date.UTC(2026, 10, 20), Date.UTC(2027, 0, 2))).toEqual(["2026-11", "2026-12", "2027-01"]);
  });
});

describe("geo", () => {
  it("measures distance", () => {
    expect(distanceMeters(HOME, OFFICE)).toBeGreaterThan(6400);
    expect(distanceMeters(HOME, OFFICE)).toBeLessThan(6600);
  });

  it("skips impossible jumps in path length", () => {
    const points = [
      { t: 0, ...HOME, acc: 5, bg: false },
      { t: 1000, lat: 10, lon: 10, acc: 5, bg: false }, // thousands of km in a second
      { t: 600_000, ...OFFICE, acc: 5, bg: false },
    ];
    const length = pathLengthMeters(points);
    expect(length).toBeGreaterThan(6400);
    expect(length).toBeLessThan(6600);
  });

  it("downsamples keeping both ends", () => {
    const items = Array.from({ length: 101 }, (_, i) => i);
    expect(downsample(items, 5)).toEqual([0, 25, 50, 75, 100]);
    expect(downsample(items, 500)).toBe(items);
  });

  it("finds stays, counting the quiet time until the first point elsewhere", () => {
    const at = (h: number, m: number, place: { lat: number; lon: number }, jitter = 0) => ({
      t: jst(2026, 12, 1, h, m) * 1000,
      lat: place.lat + jitter,
      lon: place.lon,
      acc: 20,
      bg: true,
    });
    const points = [
      at(0, 0, HOME),
      at(7, 50, HOME, 0.0003), // still home (about 33 m away)
      at(8, 20, { lat: 35.67, lon: 139.73 }), // on the way
      at(8, 40, OFFICE),
      at(12, 0, OFFICE, 0.0002),
      at(18, 0, HOME), // nothing in between: at the office until 18:00
    ];
    const stays = detectStays(points, 150, 15 * 60_000);
    expect(stays).toHaveLength(3);
    expect(stays[0]).toMatchObject({ arrival: points[0]!.t, lastSeen: points[1]!.t, departure: points[2]!.t, points: 2 });
    expect(stays[1]).toMatchObject({ arrival: points[3]!.t, departure: points[5]!.t });
    expect(stays[2]).toMatchObject({ arrival: points[5]!.t, departure: undefined });
  });

  it("merges a stay split by one stray point", () => {
    const t = (m: number) => jst(2026, 12, 1, 10, m) * 1000;
    const points = [
      { t: t(0), ...HOME, acc: 20, bg: false },
      { t: t(20), ...HOME, acc: 20, bg: false },
      { t: t(21), lat: HOME.lat + 0.01, lon: HOME.lon, acc: 20, bg: false },
      { t: t(22), ...HOME, acc: 20, bg: false },
      { t: t(50), ...HOME, acc: 20, bg: false },
    ];
    expect(detectStays(points, 150, 15 * 60_000)).toHaveLength(1);
  });

  it("finds visits and nearby points", () => {
    const points = [
      { t: 1000, ...HOME, acc: 10, bg: false },
      { t: 2000, ...OFFICE, acc: 10, bg: false },
      { t: 3000, ...HOME, acc: 10, bg: false },
    ];
    const visits = findVisits(points, HOME, 100);
    expect(visits).toHaveLength(2);
    expect(visits[0]).toMatchObject({ arrival: 1000, departure: 2000 });
    expect(pointsAround(points, 2500)).toEqual({ before: points[1], after: points[2] });
    expect(pointsAround(points, 500)).toEqual({ before: undefined, after: points[0] });
  });
});

describe("repository", () => {
  it("reads only the months around the range, caches them, and prefers .gz", async () => {
    const store = new MemoryStore(
      new Map([
        ["2026-10.json.gz", backupFile([{ t: jst(2026, 10, 15), ...HOME, acc: 5, bg: false }])],
        // 1 December 00:30 in Japan is still November in UTC
        ["2026-12.json.gz", backupFile([{ t: jst(2026, 12, 1, 0, 30), ...HOME, acc: 5, bg: false }])],
        ["2026-12.json", backupFile([], false)],
        ["notes.txt", new Uint8Array()],
      ]),
    );
    const repository = new LocationRepository(store);
    const start = parseTime("2026-12-01", "Asia/Tokyo");
    const points = await repository.points(start, start + 86_400_000);
    expect(points).toHaveLength(1);
    expect(store.reads).toBe(1);
    await repository.points(start, start + 86_400_000);
    expect(store.reads).toBe(1);
    expect((await repository.months()).map((m) => m.file.name)).toEqual(["2026-10.json.gz", "2026-12.json.gz"]);
  });
});

describe("version", () => {
  it("is the one in package.json, which the release tags", () => {
    const manifest = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")) as { version: string };
    expect(SERVER_VERSION).toBe(manifest.version);
  });
});

describe("the period find_visits searches", () => {
  const DAY = 86_400_000;
  const now = Date.UTC(2026, 11, 18, 3);

  it("is the last 30 days up to now when neither start nor end is given", () => {
    expect(DEFAULT_VISIT_DAYS).toBe(30);
    expect(visitSearchRange(undefined, undefined, now)).toEqual({ startMs: now - 30 * DAY, endMs: now + DAY });
  });

  it("is the 30 days up to end when only end is given", () => {
    const end = Date.UTC(2024, 5, 1);
    expect(visitSearchRange(undefined, end, now)).toEqual({ startMs: end - 30 * DAY, endMs: end });
  });

  it("is as long as the caller asks for when start is given", () => {
    const start = Date.UTC(2015, 0, 1);
    expect(visitSearchRange(start, undefined, now)).toEqual({ startMs: start, endMs: now + DAY });
    expect(visitSearchRange(start, now, now)).toEqual({ startMs: start, endMs: now });
  });

  it("refuses a start after the end", () => {
    expect(() => visitSearchRange(now, now - DAY, now)).toThrow("start must be before end");
  });
});
