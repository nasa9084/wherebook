/** Time zone helpers built on Intl only, so they run the same on Node and on Workers */

const formatters = new Map<string, Intl.DateTimeFormat>();

function formatter(timeZone: string): Intl.DateTimeFormat {
  let f = formatters.get(timeZone);
  if (!f) {
    f = new Intl.DateTimeFormat("en-US", {
      timeZone,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    });
    formatters.set(timeZone, f);
  }
  return f;
}

export function isValidTimeZone(timeZone: string): boolean {
  try {
    formatter(timeZone);
    return true;
  } catch {
    return false;
  }
}

interface Parts {
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
  second: number;
}

function partsAt(ms: number, timeZone: string): Parts {
  const values: Record<string, number> = {};
  for (const part of formatter(timeZone).formatToParts(new Date(ms))) {
    if (part.type !== "literal") values[part.type] = Number(part.value);
  }
  return {
    year: values.year!,
    month: values.month!,
    day: values.day!,
    hour: values.hour!,
    minute: values.minute!,
    second: values.second!,
  };
}

/** Offset of the zone from UTC at that instant, in minutes */
export function offsetMinutes(ms: number, timeZone: string): number {
  const p = partsAt(ms, timeZone);
  const asUtc = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second);
  return Math.round((asUtc - Math.floor(ms / 1000) * 1000) / 60_000);
}

/** The instant at which the wall clock in the zone shows the given time */
export function zonedToUtc(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  second: number,
  timeZone: string,
): number {
  const naive = Date.UTC(year, month - 1, day, hour, minute, second);
  let guess = naive - offsetMinutes(naive, timeZone) * 60_000;
  // Once more, for times near an offset change
  guess = naive - offsetMinutes(guess, timeZone) * 60_000;
  return guess;
}

const DATE_ONLY = /^(\d{4})-(\d{2})-(\d{2})$/;
const LOCAL_DATE_TIME = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?$/;

/**
 * Parse a time given to a tool. Accepts ISO 8601 with an offset (`2026-12-01T09:00:00+09:00`, `...Z`),
 * a local date-time without one (`2026-12-01T09:00`, read in `timeZone`), or a date (`2026-12-01`,
 * the start of that day in `timeZone`)
 */
export function parseTime(value: string, timeZone: string): number {
  const text = value.trim();
  const date = DATE_ONLY.exec(text);
  if (date) return zonedToUtc(+date[1]!, +date[2]!, +date[3]!, 0, 0, 0, timeZone);
  const local = LOCAL_DATE_TIME.exec(text);
  if (local) {
    return zonedToUtc(+local[1]!, +local[2]!, +local[3]!, +local[4]!, +local[5]!, +(local[6] ?? 0), timeZone);
  }
  const ms = Date.parse(text);
  if (Number.isNaN(ms)) throw new Error(`cannot read the time "${value}" (use ISO 8601, such as 2026-12-01T09:00:00+09:00)`);
  return ms;
}

/** The end of a range: a bare date means the end of that day (the start of the next) */
export function parseEndTime(value: string, timeZone: string): number {
  const date = DATE_ONLY.exec(value.trim());
  if (date) return zonedToUtc(+date[1]!, +date[2]!, +date[3]! + 1, 0, 0, 0, timeZone);
  return parseTime(value, timeZone);
}

const pad = (n: number, width = 2) => String(n).padStart(width, "0");

/** ISO 8601 in the zone, with its offset: `2026-12-01T09:00:00+09:00` */
export function formatTime(ms: number, timeZone: string): string {
  const p = partsAt(ms, timeZone);
  const offset = offsetMinutes(ms, timeZone);
  const sign = offset < 0 ? "-" : "+";
  const abs = Math.abs(offset);
  return `${p.year}-${pad(p.month)}-${pad(p.day)}T${pad(p.hour)}:${pad(p.minute)}:${pad(p.second)}${sign}${pad(Math.floor(abs / 60))}:${pad(abs % 60)}`;
}

/** The calendar day (`YYYY-MM-DD`) in the zone */
export function dayKey(ms: number, timeZone: string): string {
  const p = partsAt(ms, timeZone);
  return `${p.year}-${pad(p.month)}-${pad(p.day)}`;
}

/** The start of the day after `day` (`YYYY-MM-DD`) in the zone */
export function nextDayStart(day: string, timeZone: string): number {
  const [y, m, d] = day.split("-").map(Number) as [number, number, number];
  return zonedToUtc(y, m, d + 1, 0, 0, 0, timeZone);
}

/** Every `YYYY-MM` from the month of `startMs` through the month of `endMs`, in UTC */
export function utcMonthsBetween(startMs: number, endMs: number): string[] {
  const months: string[] = [];
  const start = new Date(startMs);
  let y = start.getUTCFullYear();
  let m = start.getUTCMonth() + 1;
  const end = new Date(endMs);
  const endY = end.getUTCFullYear();
  const endM = end.getUTCMonth() + 1;
  while (y < endY || (y === endY && m <= endM)) {
    months.push(`${y}-${pad(m)}`);
    m += 1;
    if (m > 12) {
      m = 1;
      y += 1;
    }
  }
  return months;
}

export function formatDuration(ms: number): string {
  const minutes = Math.round(ms / 60_000);
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  return minutes % 60 === 0 ? `${hours}h` : `${hours}h${minutes % 60}m`;
}
