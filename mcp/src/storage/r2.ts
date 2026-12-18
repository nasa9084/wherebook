import { normalizePrefix } from "./s3";
import { MAX_FILE_BYTES, StoreError, type BackupStore, type StoredFile } from "./types";

/** The subset of the Workers R2 binding this store uses (kept structural so Node builds need no Workers types) */
export interface R2BucketLike {
  list(options: { prefix?: string; delimiter?: string; cursor?: string }): Promise<{
    objects: { key: string; size: number; etag: string }[];
    truncated: boolean;
    cursor?: string;
  }>;
  get(key: string): Promise<{ size: number; arrayBuffer(): Promise<ArrayBuffer> } | null>;
}

/** An R2 bucket bound to the Worker. No keys needed */
export class R2Store implements BackupStore {
  readonly kind = "R2";
  readonly description: string;
  private readonly prefix: string;

  constructor(
    private readonly bucket: R2BucketLike,
    prefix?: string,
  ) {
    this.prefix = normalizePrefix(prefix);
    this.description = `R2 binding /${this.prefix}`;
  }

  async list(): Promise<StoredFile[]> {
    const files: StoredFile[] = [];
    let cursor: string | undefined;
    do {
      const page = await this.bucket.list({ prefix: this.prefix || undefined, delimiter: "/", cursor });
      for (const object of page.objects) {
        files.push({
          id: object.key,
          name: object.key.slice(object.key.lastIndexOf("/") + 1),
          size: object.size,
          version: object.etag,
        });
      }
      cursor = page.truncated ? page.cursor : undefined;
    } while (cursor);
    return files;
  }

  async read(file: StoredFile): Promise<Uint8Array> {
    const object = await this.bucket.get(file.id);
    if (!object) throw new StoreError(`R2 object ${file.id} not found`, 404);
    if (object.size > MAX_FILE_BYTES) throw new StoreError(`file is larger than ${MAX_FILE_BYTES} bytes`);
    return new Uint8Array(await object.arrayBuffer());
  }
}
