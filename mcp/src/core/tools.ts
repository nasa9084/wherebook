import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import type { Point } from "./format";
import { boundingBox, detectStays, downsample, findVisits, pathLengthMeters, pointsAround, stayEnd } from "./geo";
import type { LocationRepository } from "./repository";
import { dayKey, formatDuration, formatTime, isValidTimeZone, nextDayStart, parseEndTime, parseTime } from "./time";

export const SERVER_NAME = "wherebook";
/** Must equal "version" in package.json (checked by test/core.test.ts); the release takes its tag from there */
export const SERVER_VERSION = "0.1.1";

export interface ToolOptions {
  /** IANA time zone for dates without an offset and for the times in answers */
  timeZone: string;
}

const DAY_MS = 86_400_000;
/** How far back find_visits looks when no start is given */
export const DEFAULT_VISIT_DAYS = 30;

/**
 * The period find_visits searches. Every month the period touches is read into memory, so the period is short
 * unless the caller asks for more: without a start it is the DEFAULT_VISIT_DAYS days up to the end, and without
 * an end it runs up to now (plus a day, for points the clock of the phone puts slightly ahead)
 */
export function visitSearchRange(
  startMs: number | undefined,
  endMs: number | undefined,
  nowMs: number,
): { startMs: number; endMs: number } {
  const end = endMs ?? nowMs + DAY_MS;
  const start = startMs ?? (endMs ?? nowMs) - DEFAULT_VISIT_DAYS * DAY_MS;
  if (start > end) throw new Error("start must be before end");
  return { startMs: start, endMs: end };
}
const round = (value: number, digits: number) => Number(value.toFixed(digits));
const km = (meters: number) => round(meters / 1000, 2);

const timeZoneArg = z
  .string()
  .optional()
  .describe("IANA time zone (e.g. Asia/Tokyo) for dates without an offset and for times in the answer. Defaults to the server's");
const startArg = z
  .string()
  .describe("Start of the range: ISO 8601 (2026-12-01T09:00:00+09:00), a local date-time (2026-12-01T09:00) or a date (2026-12-01)");
const endArg = z
  .string()
  .describe("End of the range (exclusive). A date alone means the end of that day, so start=end=2026-12-01 is that whole day");
const accuracyArg = (fallback: number) =>
  z
    .number()
    .positive()
    .optional()
    .describe(`Ignore points whose horizontal accuracy is worse than this many metres (default ${fallback})`);

function json(value: unknown) {
  return { content: [{ type: "text" as const, text: JSON.stringify(value) }] };
}

function fail(message: string) {
  return { content: [{ type: "text" as const, text: message }], isError: true };
}

/** Register Wherebook's tools on a new MCP server */
export function createMcpServer(repository: LocationRepository, options: ToolOptions): McpServer {
  const server = new McpServer(
    { name: SERVER_NAME, version: SERVER_VERSION },
    {
      instructions:
        "Location history recorded by the Wherebook iOS app (points only: time, latitude, longitude, accuracy). " +
        "Wherebook records when the phone moves, so long gaps between points usually mean the phone stayed in one place. " +
        "Start with get_coverage to see which months exist. Times in answers are ISO 8601 with the offset of the time zone used.",
    },
  );

  const zoneOf = (requested?: string) => {
    const zone = requested ?? options.timeZone;
    if (!isValidTimeZone(zone)) throw new Error(`unknown time zone "${zone}"`);
    return zone;
  };

  const range = (start: string, end: string, zone: string, maxDays: number) => {
    const startMs = parseTime(start, zone);
    const endMs = parseEndTime(end, zone);
    if (endMs <= startMs) throw new Error("end must be after start");
    if (endMs - startMs > maxDays * DAY_MS) throw new Error(`the range must be at most ${maxDays} days`);
    return { startMs, endMs };
  };

  const formatPoint = (p: Point, zone: string) => ({
    time: formatTime(p.t, zone),
    lat: round(p.lat, 6),
    lon: round(p.lon, 6),
    accuracy_m: Math.round(p.acc),
  });

  const run = async (body: () => Promise<unknown>) => {
    try {
      return json(await body());
    } catch (error) {
      return fail(error instanceof Error ? error.message : String(error));
    }
  };

  const readOnly = { readOnlyHint: true, openWorldHint: false } as const;

  server.registerTool(
    "get_coverage",
    {
      title: "Months with location history",
      description:
        "List the months that have Wherebook backup files, with the first and last recorded point. Call this first to learn what period the data covers.",
      inputSchema: { time_zone: timeZoneArg },
      annotations: readOnly,
    },
    ({ time_zone }) =>
      run(async () => {
        const zone = zoneOf(time_zone);
        const months = await repository.months();
        let first: Point | undefined;
        let last: Point | undefined;
        if (months.length > 0) {
          first = (await repository.pointsOfMonth(months[0]!))[0];
          // Walk back past empty months to find the latest point
          for (let i = months.length - 1; i >= 0 && !last; i--) {
            const points = await repository.pointsOfMonth(months[i]!);
            last = points[points.length - 1];
          }
        }
        return {
          source: repository.store.kind,
          time_zone: zone,
          months: months.map((m) => ({ month: m.month, file: m.file.name, bytes: m.file.size })),
          first_point: first ? formatPoint(first, zone) : null,
          last_point: last ? formatPoint(last, zone) : null,
        };
      }),
  );

  server.registerTool(
    "get_track",
    {
      title: "Track for a period",
      description:
        "The recorded points between start and end, in time order, with the distance travelled and the bounding box. Long ranges are thinned evenly to max_points.",
      inputSchema: {
        start: startArg,
        end: endArg,
        max_points: z.number().int().min(2).max(5000).optional().describe("Most points to return (default 500)"),
        max_accuracy_m: accuracyArg(500),
        time_zone: timeZoneArg,
      },
      annotations: readOnly,
    },
    ({ start, end, max_points, max_accuracy_m, time_zone }) =>
      run(async () => {
        const zone = zoneOf(time_zone);
        const { startMs, endMs } = range(start, end, zone, 366);
        const all = await repository.points(startMs, endMs);
        const points = all.filter((p) => p.acc <= (max_accuracy_m ?? 500));
        const sampled = downsample(points, max_points ?? 500);
        return {
          start: formatTime(startMs, zone),
          end: formatTime(endMs, zone),
          total_points: points.length,
          dropped_for_accuracy: all.length - points.length,
          returned_points: sampled.length,
          distance_km: km(pathLengthMeters(points)),
          bounding_box: boundingBox(points) ?? null,
          points: sampled.map((p) => formatPoint(p, zone)),
        };
      }),
  );

  server.registerTool(
    "find_stays",
    {
      title: "Places stayed",
      description:
        "Places where the person stayed: the points kept within radius_m for at least min_minutes. A stay lasts until the first point elsewhere, since Wherebook records nothing while the phone does not move. Gaps in recording (phone off) also look like stays. The last stay in the range has departure null when no later point exists (the person may still be there).",
      inputSchema: {
        start: startArg,
        end: endArg,
        radius_m: z.number().min(20).max(5000).optional().describe("How far points may spread and still be one place (default 150)"),
        min_minutes: z.number().min(1).max(1440).optional().describe("Shortest stay to report (default 15)"),
        max_accuracy_m: accuracyArg(500),
        time_zone: timeZoneArg,
      },
      annotations: readOnly,
    },
    ({ start, end, radius_m, min_minutes, max_accuracy_m, time_zone }) =>
      run(async () => {
        const zone = zoneOf(time_zone);
        const { startMs, endMs } = range(start, end, zone, 92);
        const points = (await repository.points(startMs, endMs)).filter((p) => p.acc <= (max_accuracy_m ?? 500));
        const stays = detectStays(points, radius_m ?? 150, (min_minutes ?? 15) * 60_000);
        return {
          start: formatTime(startMs, zone),
          end: formatTime(endMs, zone),
          stays: stays.map((s) => ({
            arrival: formatTime(s.arrival, zone),
            last_seen: formatTime(s.lastSeen, zone),
            departure: s.departure === undefined ? null : formatTime(s.departure, zone),
            duration: formatDuration(stayEnd(s) - s.arrival),
            lat: round(s.lat, 6),
            lon: round(s.lon, 6),
            points: s.points,
          })),
        };
      }),
  );

  server.registerTool(
    "get_daily_summary",
    {
      title: "Day-by-day summary",
      description:
        "For each day in the range: number of points, distance travelled, first and last point, bounding box, and the main stays (15 minutes or longer within 150 m).",
      inputSchema: {
        start_date: z.string().describe("First day, YYYY-MM-DD"),
        end_date: z.string().describe("Last day (inclusive), YYYY-MM-DD"),
        max_accuracy_m: accuracyArg(500),
        time_zone: timeZoneArg,
      },
      annotations: readOnly,
    },
    ({ start_date, end_date, max_accuracy_m, time_zone }) =>
      run(async () => {
        const zone = zoneOf(time_zone);
        const { startMs, endMs } = range(start_date, end_date, zone, 92);
        const points = (await repository.points(startMs, endMs)).filter((p) => p.acc <= (max_accuracy_m ?? 500));
        const byDay = new Map<string, Point[]>();
        for (const p of points) {
          const key = dayKey(p.t, zone);
          let list = byDay.get(key);
          if (!list) byDay.set(key, (list = []));
          list.push(p);
        }
        const stays = detectStays(points, 150, 15 * 60_000);
        const days = [];
        for (let day = dayKey(startMs, zone); ; ) {
          const dayStart = parseTime(day, zone);
          if (dayStart >= endMs) break;
          const dayEnd = nextDayStart(day, zone);
          const list = byDay.get(day) ?? [];
          days.push({
            date: day,
            points: list.length,
            distance_km: km(pathLengthMeters(list)),
            first_point: list[0] ? formatTime(list[0].t, zone) : null,
            last_point: list.length ? formatTime(list[list.length - 1]!.t, zone) : null,
            bounding_box: boundingBox(list) ?? null,
            stays: stays
              .filter((s) => s.arrival < dayEnd && stayEnd(s) > dayStart)
              .map((s) => ({
                from: formatTime(Math.max(s.arrival, dayStart), zone),
                to: formatTime(Math.min(stayEnd(s), dayEnd), zone),
                lat: round(s.lat, 5),
                lon: round(s.lon, 5),
              })),
          });
          day = dayKey(dayEnd, zone);
        }
        return { time_zone: zone, days };
      }),
  );

  server.registerTool(
    "find_visits",
    {
      title: "When was I at this place",
      description:
        "Each time the recorded points came within radius_m of a place, newest first. Without start, searches only the 30 days up to end (up to now without end): give start to search a longer period, however long. The answer says which period was searched.",
      inputSchema: {
        lat: z.number().min(-90).max(90).describe("Latitude of the place"),
        lon: z.number().min(-180).max(180).describe("Longitude of the place"),
        radius_m: z.number().min(10).max(50_000).optional().describe("How close counts as being there (default 200)"),
        start: startArg.optional(),
        end: endArg.optional(),
        limit: z.number().int().min(1).max(500).optional().describe("Most visits to return (default 50)"),
        max_accuracy_m: accuracyArg(500),
        time_zone: timeZoneArg,
      },
      annotations: readOnly,
    },
    ({ lat, lon, radius_m, start, end, limit, max_accuracy_m, time_zone }) =>
      run(async () => {
        const zone = zoneOf(time_zone);
        const range = visitSearchRange(
          start ? parseTime(start, zone) : undefined,
          end ? parseEndTime(end, zone) : undefined,
          Date.now(),
        );
        const all = await repository.points(range.startMs, range.endMs);
        const points = all.filter((p) => p.acc <= (max_accuracy_m ?? 500));
        const visits = findVisits(points, { lat, lon }, radius_m ?? 200).reverse();
        return {
          searched: { start: formatTime(range.startMs, zone), end: formatTime(range.endMs, zone) },
          total_visits: visits.length,
          visits: visits.slice(0, limit ?? 50).map((v) => ({
            arrival: formatTime(v.arrival, zone),
            last_seen: formatTime(v.lastSeen, zone),
            departure: v.departure === undefined ? null : formatTime(v.departure, zone),
            duration: formatDuration((v.departure ?? v.lastSeen) - v.arrival),
            closest_m: Math.round(v.closestMeters),
            points: v.points,
          })),
        };
      }),
  );

  server.registerTool(
    "get_location_at",
    {
      title: "Where was I at a time",
      description:
        "The last recorded point at or before the time and the first one after it. If the two are close together, the person was most likely there the whole time in between.",
      inputSchema: {
        time: z.string().describe("ISO 8601 time, or a local date-time in the time zone"),
        search_days: z.number().min(1).max(60).optional().describe("How many days before and after to search (default 7)"),
        time_zone: timeZoneArg,
      },
      annotations: readOnly,
    },
    ({ time, search_days, time_zone }) =>
      run(async () => {
        const zone = zoneOf(time_zone);
        const at = parseTime(time, zone);
        const window = (search_days ?? 7) * DAY_MS;
        const points = await repository.points(at - window, at + window);
        const { before, after } = pointsAround(points, at);
        return {
          time: formatTime(at, zone),
          before: before ? { ...formatPoint(before, zone), minutes_before: Math.round((at - before.t) / 60_000) } : null,
          after: after ? { ...formatPoint(after, zone), minutes_after: Math.round((after.t - at) / 60_000) } : null,
        };
      }),
  );

  return server;
}
