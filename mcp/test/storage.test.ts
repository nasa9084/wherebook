import { createServer, type Server } from "node:http";
import { generateKeyPairSync, createVerify } from "node:crypto";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { createStore } from "../src/storage/config";
import { GoogleDriveStore } from "../src/storage/gdrive";
import { S3Store } from "../src/storage/s3";

describe("S3Store", () => {
  let server: Server;
  let endpoint: string;
  const requests: { url: string; auth: string }[] = [];
  const objects = new Map([
    ["backups/wherebook/2026-11.json.gz", "november"],
    ["backups/wherebook/2026-12.json.gz", "december & more"],
  ]);

  beforeAll(async () => {
    server = createServer((req, res) => {
      requests.push({ url: req.url!, auth: String(req.headers.authorization) });
      const url = new URL(req.url!, "http://x");
      if (url.pathname === "/bucket/" && url.searchParams.get("list-type") === "2") {
        const keys = [...objects.keys()].filter((k) => k.startsWith(url.searchParams.get("prefix") ?? ""));
        // One key per page, to exercise continuation
        const index = Number(url.searchParams.get("continuation-token") ?? 0);
        const key = keys[index]!;
        const more = index + 1 < keys.length;
        res.end(`<?xml version="1.0" encoding="UTF-8"?><ListBucketResult><IsTruncated>${more}</IsTruncated>
<Contents><Key>${key}</Key><LastModified>2026-12-01T00:00:00.000Z</LastModified><ETag>&quot;etag${index}&quot;</ETag><Size>${objects.get(key)!.length}</Size></Contents>
${more ? `<NextContinuationToken>${index + 1}</NextContinuationToken>` : ""}</ListBucketResult>`);
        return;
      }
      const key = decodeURIComponent(url.pathname.replace(/^\/bucket\//, ""));
      const body = objects.get(key);
      if (!body) {
        res.statusCode = 404;
        res.end("<Error><Code>NoSuchKey</Code></Error>");
        return;
      }
      res.end(body);
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const address = server.address();
    endpoint = `http://127.0.0.1:${typeof address === "object" && address ? address.port : 0}`;
  });
  afterAll(() => server.close());

  it("lists pages and reads objects with signed requests", async () => {
    const store = new S3Store({
      endpoint,
      bucket: "bucket",
      prefix: "backups/wherebook",
      accessKeyId: "AKID",
      secretAccessKey: "secret",
    });
    const files = await store.list();
    expect(files).toEqual([
      { id: "backups/wherebook/2026-11.json.gz", name: "2026-11.json.gz", size: 8, version: '"etag0"' },
      { id: "backups/wherebook/2026-12.json.gz", name: "2026-12.json.gz", size: 15, version: '"etag1"' },
    ]);
    expect(new TextDecoder().decode(await store.read(files[1]!))).toBe("december & more");
    expect(requests[0]!.url).toContain("prefix=backups%2Fwherebook%2F");
    expect(requests.every((r) => r.auth.startsWith("AWS4-HMAC-SHA256 Credential=AKID/"))).toBe(true);
    await expect(store.read({ id: "missing", name: "missing", version: "" })).rejects.toThrow(/404 NoSuchKey/);
  });
});

describe("GoogleDriveStore", () => {
  it("signs in as a service account and lists the folder", async () => {
    const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
    const pem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
    const store = createStore({
      STORAGE: "gdrive",
      GDRIVE_FOLDER_ID: "folder123",
      GDRIVE_SERVICE_ACCOUNT_JSON: JSON.stringify({ client_email: "mcp@example.iam.gserviceaccount.com", private_key: pem }),
    });
    expect(store).toBeInstanceOf(GoogleDriveStore);

    let assertion = "";
    const fetchMock = vi.fn(async (input: string | URL | Request, init?: RequestInit) => {
      const url = String(input);
      if (url === "https://oauth2.googleapis.com/token") {
        assertion = new URLSearchParams(String(init!.body)).get("assertion")!;
        return Response.json({ access_token: "token-1", expires_in: 3600 });
      }
      expect(new Headers(init?.headers).get("authorization")).toBe("Bearer token-1");
      if (url.includes("alt=media")) return new Response("file body");
      const q = new URL(url).searchParams.get("q");
      expect(q).toBe("'folder123' in parents and trashed = false");
      return Response.json({ files: [{ id: "f1", name: "2026-12.json.gz", size: "9", md5Checksum: "abc" }] });
    });
    vi.stubGlobal("fetch", fetchMock);
    try {
      const files = await store.list();
      expect(files).toEqual([{ id: "f1", name: "2026-12.json.gz", size: 9, version: "abc" }]);
      expect(new TextDecoder().decode(await store.read(files[0]!))).toBe("file body");
      // Token reused
      expect(fetchMock.mock.calls.filter(([u]) => String(u).includes("oauth2")).length).toBe(1);
    } finally {
      vi.unstubAllGlobals();
    }

    const [header, claims, signature] = assertion.split(".");
    const verify = createVerify("RSA-SHA256");
    verify.update(`${header}.${claims}`);
    expect(verify.verify(publicKey, Buffer.from(signature!, "base64url"))).toBe(true);
    const payload = JSON.parse(Buffer.from(claims!, "base64url").toString());
    expect(payload).toMatchObject({
      iss: "mcp@example.iam.gserviceaccount.com",
      scope: "https://www.googleapis.com/auth/drive.readonly",
      aud: "https://oauth2.googleapis.com/token",
    });
  });
});

describe("createStore", () => {
  it("explains missing settings", () => {
    expect(() => createStore({})).toThrow(/STORAGE/);
    expect(() => createStore({ STORAGE: "s3" })).toThrow(/S3_ENDPOINT/);
    expect(() => createStore({ STORAGE: "gdrive", GDRIVE_FOLDER_ID: "x" })).toThrow(/GDRIVE_CLIENT_ID/);
    expect(() => createStore({ STORAGE: "r2" })).toThrow(/BACKUP_BUCKET/);
  });
});
