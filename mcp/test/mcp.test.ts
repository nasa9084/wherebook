import { describe, expect, it } from "vitest";
import { handleMcpRequest } from "../src/core/http";
import { LocationRepository } from "../src/core/repository";
import { backupFile, jst, MemoryStore } from "./helpers";

const HOME = { lat: 35.681236, lon: 139.767125 };
const OFFICE = { lat: 35.658034, lon: 139.701636 };

const repository = new LocationRepository(
  new MemoryStore(
    new Map([
      [
        "2026-12.json.gz",
        backupFile([
          { t: jst(2026, 12, 1, 0), ...HOME, acc: 10, bg: true },
          { t: jst(2026, 12, 1, 8, 30), ...OFFICE, acc: 10, bg: true },
          { t: jst(2026, 12, 1, 18), ...HOME, acc: 10, bg: true },
          { t: jst(2026, 12, 2, 9), ...OFFICE, acc: 3000, bg: true },
        ]),
      ],
    ]),
  ),
);

async function rpc(method: string, params: unknown) {
  const response = await handleMcpRequest(
    new Request("http://localhost/mcp", {
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
    }),
    repository,
    { timeZone: "Asia/Tokyo" },
  );
  expect(response.status).toBe(200);
  return (await response.json()) as { result: any; error?: unknown };
}

async function call(name: string, args: Record<string, unknown>) {
  const { result } = await rpc("tools/call", { name, arguments: args });
  expect(result.isError, result.content?.[0]?.text).toBeFalsy();
  return JSON.parse(result.content[0].text);
}

describe("MCP over HTTP", () => {
  it("initializes and lists the tools", async () => {
    const init = await rpc("initialize", {
      protocolVersion: "2025-06-18",
      capabilities: {},
      clientInfo: { name: "test", version: "1" },
    });
    expect(init.result.serverInfo.name).toBe("wherebook");
    const { result } = await rpc("tools/list", {});
    expect(result.tools.map((t: { name: string }) => t.name).sort()).toEqual([
      "find_stays",
      "find_visits",
      "get_coverage",
      "get_daily_summary",
      "get_location_at",
      "get_track",
    ]);
    expect(result.tools.every((t: any) => t.annotations?.readOnlyHint)).toBe(true);
  });

  it("answers the tools", async () => {
    const coverage = await call("get_coverage", {});
    expect(coverage.months).toEqual([{ month: "2026-12", file: "2026-12.json.gz", bytes: expect.any(Number) }]);
    expect(coverage.first_point.time).toBe("2026-12-01T00:00:00+09:00");

    const track = await call("get_track", { start: "2026-12-01", end: "2026-12-02" });
    expect(track.total_points).toBe(3);
    expect(track.dropped_for_accuracy).toBe(1);
    expect(track.distance_km).toBeGreaterThan(12.5);

    const stays = await call("find_stays", { start: "2026-12-01", end: "2026-12-01" });
    expect(stays.stays.map((s: any) => s.duration)).toEqual(["8h30m", "9h30m", "0m"]);

    const summary = await call("get_daily_summary", { start_date: "2026-12-01", end_date: "2026-12-02" });
    expect(summary.days.map((d: any) => [d.date, d.points])).toEqual([
      ["2026-12-01", 3],
      ["2026-12-02", 0],
    ]);

    const visits = await call("find_visits", { ...OFFICE, radius_m: 100, start: "2026-11-01", end: "2026-12-31" });
    expect(visits.searched).toEqual({ start: "2026-11-01T00:00:00+09:00", end: "2027-01-01T00:00:00+09:00" });
    expect(visits.total_visits).toBe(1);
    expect(visits.visits[0].arrival).toBe("2026-12-01T08:30:00+09:00");

    const at = await call("get_location_at", { time: "2026-12-01T12:00" });
    expect(at.before.minutes_before).toBe(210);
    expect(at.after.time).toBe("2026-12-01T18:00:00+09:00");
  });

  it("reports bad input as a tool error", async () => {
    const { result } = await rpc("tools/call", { name: "get_track", arguments: { start: "2026-12-02", end: "2026-12-01" } });
    expect(result.isError).toBe(true);
    expect(result.content[0].text).toMatch(/after start/);
  });

  it("refuses GET", async () => {
    const response = await handleMcpRequest(new Request("http://localhost/mcp"), repository, { timeZone: "UTC" });
    expect(response.status).toBe(405);
  });
});
