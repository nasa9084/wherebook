import { AwsClient } from "aws4fetch";
import { MAX_FILE_BYTES, readLimited, StoreError, type BackupStore, type StoredFile } from "./types";

export interface S3Options {
  /** e.g. `https://<account>.r2.cloudflarestorage.com`, `https://s3.ap-northeast-1.amazonaws.com`, `http://minio:9000` */
  endpoint: string;
  bucket: string;
  /** Folder inside the bucket, e.g. `wherebook/` */
  prefix?: string;
  /** `auto` for R2 */
  region?: string;
  accessKeyId: string;
  secretAccessKey: string;
  /** `https://<bucket>.<endpoint host>/key` instead of `https://<endpoint host>/<bucket>/key` */
  virtualHostedStyle?: boolean;
}

/** Any S3-compatible storage (Cloudflare R2, AWS S3, MinIO, ...), signed with SigV4 */
export class S3Store implements BackupStore {
  readonly kind = "S3-compatible storage";
  readonly description: string;
  private readonly client: AwsClient;
  private readonly base: string;
  private readonly prefix: string;

  constructor(private readonly options: S3Options) {
    const endpoint = new URL(options.endpoint);
    this.prefix = normalizePrefix(options.prefix);
    this.description = `S3-compatible storage ${endpoint.host}/${options.bucket}/${this.prefix}`;
    this.client = new AwsClient({
      accessKeyId: options.accessKeyId,
      secretAccessKey: options.secretAccessKey,
      service: "s3",
      region: options.region || "auto",
    });
    const origin = endpoint.origin;
    this.base = options.virtualHostedStyle
      ? `${endpoint.protocol}//${options.bucket}.${endpoint.host}`
      : `${origin}/${encodeURIComponent(options.bucket)}`;
  }

  async list(): Promise<StoredFile[]> {
    const files: StoredFile[] = [];
    let token: string | undefined;
    do {
      const url = new URL(`${this.base}/`);
      url.searchParams.set("list-type", "2");
      if (this.prefix) url.searchParams.set("prefix", this.prefix);
      // Only the files directly in the folder
      url.searchParams.set("delimiter", "/");
      if (token) url.searchParams.set("continuation-token", token);
      const response = await this.client.fetch(url.toString());
      const body = await response.text();
      if (!response.ok) throw new StoreError(`S3 list failed: ${response.status} ${errorCode(body)}`, response.status);
      for (const contents of body.matchAll(/<Contents>([\s\S]*?)<\/Contents>/g)) {
        const xml = contents[1]!;
        const key = xmlText(xml, "Key");
        if (!key) continue;
        files.push({
          id: key,
          name: key.slice(key.lastIndexOf("/") + 1),
          size: Number(xmlText(xml, "Size") ?? 0),
          version: xmlText(xml, "ETag") ?? xmlText(xml, "LastModified") ?? "",
        });
      }
      token = xmlText(body, "IsTruncated") === "true" ? xmlText(body, "NextContinuationToken") : undefined;
    } while (token);
    return files;
  }

  async read(file: StoredFile): Promise<Uint8Array> {
    const path = file.id.split("/").map(encodeURIComponent).join("/");
    const response = await this.client.fetch(`${this.base}/${path}`);
    if (!response.ok) {
      throw new StoreError(`S3 get ${file.name} failed: ${response.status} ${errorCode(await response.text())}`, response.status);
    }
    return readLimited(response, MAX_FILE_BYTES);
  }
}

export function normalizePrefix(prefix: string | undefined): string {
  const trimmed = (prefix ?? "").replace(/^\/+/, "");
  return trimmed && !trimmed.endsWith("/") ? `${trimmed}/` : trimmed;
}

function xmlText(xml: string, tag: string): string | undefined {
  const match = new RegExp(`<${tag}>([\\s\\S]*?)</${tag}>`).exec(xml);
  return match ? decodeXml(match[1]!) : undefined;
}

function decodeXml(text: string): string {
  return text.replace(/&(quot|amp|apos|lt|gt|#\d+|#x[0-9a-fA-F]+);/g, (_, entity: string) => {
    switch (entity) {
      case "quot":
        return '"';
      case "amp":
        return "&";
      case "apos":
        return "'";
      case "lt":
        return "<";
      case "gt":
        return ">";
      default:
        return String.fromCodePoint(entity[1] === "x" ? parseInt(entity.slice(2), 16) : parseInt(entity.slice(1), 10));
    }
  });
}

function errorCode(body: string): string {
  return xmlText(body, "Code") ?? "";
}
