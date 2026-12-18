import { MAX_FILE_BYTES, readLimited, StoreError, type BackupStore, type StoredFile } from "./types";

const SCOPE = "https://www.googleapis.com/auth/drive.readonly";
const TOKEN_URL = "https://oauth2.googleapis.com/token";
const DRIVE_API = "https://www.googleapis.com/drive/v3";

export type GoogleCredentials =
  | {
      /** The JSON key of a service account that the backup folder is shared with */
      kind: "service_account";
      clientEmail: string;
      privateKey: string;
    }
  | {
      /** An OAuth client and a refresh token for the user's own account */
      kind: "refresh_token";
      clientId: string;
      clientSecret: string;
      refreshToken: string;
    };

export function serviceAccountFromJson(json: string): GoogleCredentials {
  let key: { client_email?: unknown; private_key?: unknown };
  try {
    key = JSON.parse(json);
  } catch {
    throw new Error("GDRIVE_SERVICE_ACCOUNT_JSON is not valid JSON");
  }
  if (typeof key.client_email !== "string" || typeof key.private_key !== "string") {
    throw new Error("GDRIVE_SERVICE_ACCOUNT_JSON needs client_email and private_key");
  }
  return { kind: "service_account", clientEmail: key.client_email, privateKey: key.private_key };
}

/** The Wherebook backup folder in Google Drive, read with the Drive v3 API */
export class GoogleDriveStore implements BackupStore {
  readonly kind = "Google Drive";
  readonly description: string;
  private token?: { value: string; expiresAt: number };
  private signingKey?: Promise<CryptoKey>;

  constructor(
    private readonly folderId: string,
    private readonly credentials: GoogleCredentials,
  ) {
    if (!/^[\w-]+$/.test(folderId)) throw new Error("GDRIVE_FOLDER_ID looks wrong (copy the ID from the folder's URL)");
    this.description =
      credentials.kind === "service_account"
        ? `Google Drive folder ${folderId} (service account ${credentials.clientEmail})`
        : `Google Drive folder ${folderId}`;
  }

  async list(): Promise<StoredFile[]> {
    const files: StoredFile[] = [];
    let pageToken: string | undefined;
    do {
      const url = new URL(`${DRIVE_API}/files`);
      url.searchParams.set("q", `'${this.folderId}' in parents and trashed = false`);
      url.searchParams.set("fields", "nextPageToken,files(id,name,size,md5Checksum,modifiedTime)");
      url.searchParams.set("pageSize", "1000");
      url.searchParams.set("supportsAllDrives", "true");
      url.searchParams.set("includeItemsFromAllDrives", "true");
      if (pageToken) url.searchParams.set("pageToken", pageToken);
      const response = await this.send(url.toString());
      const body = (await response.json()) as {
        nextPageToken?: string;
        files: { id: string; name: string; size?: string; md5Checksum?: string; modifiedTime?: string }[];
      };
      for (const file of body.files) {
        files.push({
          id: file.id,
          name: file.name,
          size: file.size ? Number(file.size) : undefined,
          version: file.md5Checksum ?? file.modifiedTime ?? "",
        });
      }
      pageToken = body.nextPageToken;
    } while (pageToken);
    return files;
  }

  async read(file: StoredFile): Promise<Uint8Array> {
    const response = await this.send(`${DRIVE_API}/files/${encodeURIComponent(file.id)}?alt=media&supportsAllDrives=true`);
    return readLimited(response, MAX_FILE_BYTES);
  }

  /** GET with the access token; on 401, get a new token once and try again */
  private async send(url: string): Promise<Response> {
    for (let attempt = 0; ; attempt++) {
      const response = await fetch(url, { headers: { Authorization: `Bearer ${await this.accessToken()}` } });
      if (response.status === 401 && attempt === 0) {
        this.token = undefined;
        continue;
      }
      if (!response.ok) {
        const text = await response.text();
        let message = text.slice(0, 200);
        try {
          message = (JSON.parse(text) as { error?: { message?: string } }).error?.message ?? message;
        } catch {
          // not JSON
        }
        throw new StoreError(`Google Drive returned ${response.status}: ${message}`, response.status);
      }
      return response;
    }
  }

  private async accessToken(): Promise<string> {
    if (this.token && Date.now() < this.token.expiresAt - 60_000) return this.token.value;
    const body =
      this.credentials.kind === "service_account"
        ? new URLSearchParams({
            grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
            assertion: await this.serviceAccountAssertion(),
          })
        : new URLSearchParams({
            grant_type: "refresh_token",
            client_id: this.credentials.clientId,
            client_secret: this.credentials.clientSecret,
            refresh_token: this.credentials.refreshToken,
          });
    const response = await fetch(TOKEN_URL, { method: "POST", body });
    const json = (await response.json()) as { access_token?: string; expires_in?: number; error?: string; error_description?: string };
    if (!response.ok || !json.access_token) {
      throw new StoreError(`Google sign-in failed: ${json.error ?? response.status} ${json.error_description ?? ""}`.trim(), response.status);
    }
    this.token = { value: json.access_token, expiresAt: Date.now() + (json.expires_in ?? 3600) * 1000 };
    return json.access_token;
  }

  private async serviceAccountAssertion(): Promise<string> {
    if (this.credentials.kind !== "service_account") throw new Error("not a service account");
    const now = Math.floor(Date.now() / 1000);
    const header = { alg: "RS256", typ: "JWT" };
    const claims = { iss: this.credentials.clientEmail, scope: SCOPE, aud: TOKEN_URL, iat: now, exp: now + 3600 };
    const unsigned = `${base64url(JSON.stringify(header))}.${base64url(JSON.stringify(claims))}`;
    this.signingKey ??= importPrivateKey(this.credentials.privateKey);
    const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", await this.signingKey, new TextEncoder().encode(unsigned));
    return `${unsigned}.${base64url(new Uint8Array(signature))}`;
  }
}

function importPrivateKey(pem: string): Promise<CryptoKey> {
  const base64 = pem
    .replace(/\\n/g, "\n")
    .replace(/-----(BEGIN|END) PRIVATE KEY-----/g, "")
    .replace(/\s+/g, "");
  const der = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
  return crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
}

function base64url(input: string | Uint8Array): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
