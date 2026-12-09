import type { Point } from "./format";

const EARTH_RADIUS_M = 6_371_008.8;

export function distanceMeters(a: { lat: number; lon: number }, b: { lat: number; lon: number }): number {
  const toRad = Math.PI / 180;
  const dLat = (b.lat - a.lat) * toRad;
  const dLon = (b.lon - a.lon) * toRad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * toRad) * Math.cos(b.lat * toRad) * Math.sin(dLon / 2) ** 2;
  return 2 * EARTH_RADIUS_M * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** Faster than any airliner: a jump like this is a bad fix, not travel */
const MAX_SPEED_MPS = 1_000_000 / 3600;

/** Distance travelled along the points (sorted by time), skipping jumps faster than an airliner */
export function pathLengthMeters(points: Point[]): number {
  let total = 0;
  let previous: Point | undefined;
  for (const point of points) {
    if (previous) {
      const d = distanceMeters(previous, point);
      const seconds = (point.t - previous.t) / 1000;
      if (seconds > 0 && d / seconds > MAX_SPEED_MPS) continue;
      total += d;
    }
    previous = point;
  }
  return total;
}

export interface BoundingBox {
  south: number;
  west: number;
  north: number;
  east: number;
}

export function boundingBox(points: Point[]): BoundingBox | undefined {
  if (points.length === 0) return undefined;
  let south = 90;
  let north = -90;
  let west = 180;
  let east = -180;
  for (const p of points) {
    south = Math.min(south, p.lat);
    north = Math.max(north, p.lat);
    west = Math.min(west, p.lon);
    east = Math.max(east, p.lon);
  }
  return { south, west, north, east };
}

/** At most `max` points, spread evenly through the list, always keeping the first and the last */
export function downsample<T>(items: T[], max: number): T[] {
  if (items.length <= max) return items;
  if (max <= 1) return items.slice(0, max);
  const result: T[] = [];
  const step = (items.length - 1) / (max - 1);
  for (let i = 0; i < max; i++) result.push(items[Math.round(i * step)]!);
  return result;
}

export interface Stay {
  /** Time of the first point at the place */
  arrival: number;
  /** Time of the last point at the place */
  lastSeen: number;
  /**
   * Time of the first point elsewhere afterwards, if there is one. Wherebook records on movement,
   * so this is close to when the stay ended; no points in between means the phone did not move
   */
  departure?: number;
  lat: number;
  lon: number;
  points: number;
}

/** How long a stay made of a single point must last */
const SINGLE_POINT_STAY_MS = 60 * 60_000;

export function stayEnd(stay: Stay): number {
  return stay.departure ?? stay.lastSeen;
}

/**
 * Places where the points stayed within `radiusMeters` of their centre for at least `minDurationMs`.
 * The duration runs to the first point elsewhere, because Wherebook may record nothing at all while
 * the phone stays put (for example overnight at home in the coarse recording mode)
 */
export function detectStays(points: Point[], radiusMeters: number, minDurationMs: number): Stay[] {
  const stays: Stay[] = [];
  let cluster: Point[] = [];
  let sumLat = 0;
  let sumLon = 0;

  const close = (next?: Point) => {
    if (cluster.length === 0) return;
    const stay: Stay = {
      arrival: cluster[0]!.t,
      lastSeen: cluster[cluster.length - 1]!.t,
      departure: next?.t,
      lat: sumLat / cluster.length,
      lon: sumLon / cluster.length,
      points: cluster.length,
    };
    // A lone point followed by a gap is often just a point on the way (no fix while on a subway,
    // for example), so it needs a longer quiet time before it counts
    const needed = cluster.length === 1 ? Math.max(minDurationMs, SINGLE_POINT_STAY_MS) : minDurationMs;
    // The last place in the range is kept whatever its length: the person may still be there
    if (!next || stayEnd(stay) - stay.arrival >= needed) stays.push(stay);
  };

  for (const point of points) {
    if (cluster.length > 0) {
      const center = { lat: sumLat / cluster.length, lon: sumLon / cluster.length };
      if (distanceMeters(center, point) > radiusMeters) {
        close(point);
        cluster = [];
        sumLat = 0;
        sumLon = 0;
      }
    }
    cluster.push(point);
    sumLat += point.lat;
    sumLon += point.lon;
  }
  close();
  return mergeNearbyStays(stays, radiusMeters);
}

/** Join back-to-back stays at the same place (one stray fix in the middle splits a stay in two) */
function mergeNearbyStays(stays: Stay[], radiusMeters: number): Stay[] {
  const merged: Stay[] = [];
  for (const stay of stays) {
    const last = merged[merged.length - 1];
    if (last && distanceMeters(last, stay) <= radiusMeters && stay.arrival - stayEnd(last) <= 30 * 60_000) {
      const total = last.points + stay.points;
      last.lat = (last.lat * last.points + stay.lat * stay.points) / total;
      last.lon = (last.lon * last.points + stay.lon * stay.points) / total;
      last.points = total;
      last.lastSeen = stay.lastSeen;
      last.departure = stay.departure;
    } else {
      merged.push({ ...stay });
    }
  }
  return merged;
}

export interface Visit {
  arrival: number;
  lastSeen: number;
  departure?: number;
  points: number;
  closestMeters: number;
}

/** Each time the points came within `radiusMeters` of a place */
export function findVisits(points: Point[], target: { lat: number; lon: number }, radiusMeters: number): Visit[] {
  const visits: Visit[] = [];
  let current: Visit | undefined;
  for (const point of points) {
    const d = distanceMeters(target, point);
    if (d <= radiusMeters) {
      if (current) {
        current.lastSeen = point.t;
        current.points += 1;
        current.closestMeters = Math.min(current.closestMeters, d);
      } else {
        current = { arrival: point.t, lastSeen: point.t, points: 1, closestMeters: d };
      }
    } else if (current) {
      current.departure = point.t;
      visits.push(current);
      current = undefined;
    }
  }
  if (current) visits.push(current);
  return visits;
}

/** The last point at or before `time` and the first point after it (points sorted by time) */
export function pointsAround(points: Point[], time: number): { before?: Point; after?: Point } {
  let lo = 0;
  let hi = points.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (points[mid]!.t <= time) lo = mid + 1;
    else hi = mid;
  }
  return { before: points[lo - 1], after: points[lo] };
}
