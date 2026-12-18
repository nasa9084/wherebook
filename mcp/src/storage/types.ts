/** A place where Wherebook's monthly backup files are kept */
export interface BackupStore {
  /** The kind of storage, for the coverage tool's answer (no identifiers) */
  readonly kind: string;
  /** Human-readable description for the server's own log, without secrets */
  readonly description: string;
  /** Every file in the backup location (the caller picks out the monthly ones) */
  list(): Promise<StoredFile[]>;
  /** The contents of a file returned by `list()` */
  read(file: StoredFile): Promise<Uint8Array>;
}

export interface StoredFile {
  /** Store-specific identifier (an object key, a Drive file ID) */
  id: string;
  /** File name without folders */
  name: string;
  size?: number;
  /** Changes whenever the contents change (ETag, md5, modification time); used for caching */
  version: string;
}

export class StoreError extends Error {
  constructor(
    message: string,
    readonly status?: number,
  ) {
    super(message);
    this.name = "StoreError";
  }
}

/** Read a fetch Response body, refusing anything larger than `maxBytes` */
export async function readLimited(response: Response, maxBytes: number): Promise<Uint8Array> {
  const declared = Number(response.headers.get("content-length") ?? "0");
  if (declared > maxBytes) throw new StoreError(`file is larger than ${maxBytes} bytes`);
  const buffer = new Uint8Array(await response.arrayBuffer());
  if (buffer.byteLength > maxBytes) throw new StoreError(`file is larger than ${maxBytes} bytes`);
  return buffer;
}

/** Same limit as the app's import (`LocationBackup.maxFileSize`) */
export const MAX_FILE_BYTES = 200 * 1024 * 1024;
