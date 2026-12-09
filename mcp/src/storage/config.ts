import { GoogleDriveStore, serviceAccountFromJson } from "./gdrive";
import { R2Store, type R2BucketLike } from "./r2";
import { S3Store } from "./s3";
import type { BackupStore } from "./types";

/** Settings as environment variables (Node) or Worker vars and secrets */
export type StoreSettings = Record<string, unknown>;

function text(settings: StoreSettings, name: string): string | undefined {
  const value = settings[name];
  return typeof value === "string" && value.trim() !== "" ? value.trim() : undefined;
}

function required(settings: StoreSettings, name: string, storage: string): string {
  const value = text(settings, name);
  if (!value) throw new Error(`${name} is required when STORAGE=${storage}`);
  return value;
}

/**
 * Build the store named by `STORAGE`: `s3`, `gdrive`, or (on Workers) `r2`.
 * Without `STORAGE`, `r2` is used when a `BACKUP_BUCKET` binding exists
 */
export function createStore(settings: StoreSettings): BackupStore {
  const bucket = settings.BACKUP_BUCKET as R2BucketLike | undefined;
  const storage = (text(settings, "STORAGE") ?? (bucket ? "r2" : "")).toLowerCase();
  switch (storage) {
    case "r2":
      if (!bucket) throw new Error("STORAGE=r2 needs an R2 bucket bound as BACKUP_BUCKET (Workers only)");
      return new R2Store(bucket, text(settings, "BACKUP_PREFIX"));
    case "s3":
      return new S3Store({
        endpoint: required(settings, "S3_ENDPOINT", storage),
        bucket: required(settings, "S3_BUCKET", storage),
        prefix: text(settings, "BACKUP_PREFIX"),
        region: text(settings, "S3_REGION"),
        accessKeyId: required(settings, "S3_ACCESS_KEY_ID", storage),
        secretAccessKey: required(settings, "S3_SECRET_ACCESS_KEY", storage),
        virtualHostedStyle: text(settings, "S3_VIRTUAL_HOSTED_STYLE") === "true",
      });
    case "gdrive": {
      const folderId = required(settings, "GDRIVE_FOLDER_ID", storage);
      const serviceAccount = text(settings, "GDRIVE_SERVICE_ACCOUNT_JSON");
      if (serviceAccount) return new GoogleDriveStore(folderId, serviceAccountFromJson(serviceAccount));
      return new GoogleDriveStore(folderId, {
        kind: "refresh_token",
        clientId: required(settings, "GDRIVE_CLIENT_ID", storage),
        clientSecret: required(settings, "GDRIVE_CLIENT_SECRET", storage),
        refreshToken: required(settings, "GDRIVE_REFRESH_TOKEN", storage),
      });
    }
    case "":
      throw new Error("set STORAGE to s3, gdrive or r2");
    default:
      throw new Error(`unknown STORAGE "${storage}" (use s3, gdrive or r2)`);
  }
}
