# Wherebook MCP

A remote [MCP](https://modelcontextprotocol.io/) server that lets an AI assistant (Claude, for example) read the location history recorded by Wherebook. It reads the monthly backup files the app already writes (`YYYY-MM.json.gz`, the same format as a manual export), so nothing on the phone has to serve anything. It only reads: it never changes or deletes a file.

It runs in two places from the same code:

- **A container** (Kubernetes, Docker): a plain HTTP server with no OAuth of its own, meant to sit behind something that authenticates.
- **Cloudflare Workers**: with its own OAuth, so claude.ai can connect directly. A deploy button sets it up in your account.

## Tools

| Tool | What it answers |
| --- | --- |
| `get_coverage` | Which months have backup files, and the first and last recorded point |
| `get_track` | The points between two times (thinned to `max_points`), the distance travelled and the bounding box |
| `find_stays` | Places stayed at for a while (points within `radius_m` for at least `min_minutes`) |
| `get_daily_summary` | Per day: points, distance, first and last point, bounding box, stays |
| `find_visits` | Every time the points came near a given place, newest first. Searches the last 30 days unless `start` says otherwise |
| `get_location_at` | The recorded points just before and after a given time |

Times can be given as ISO 8601 with an offset, a local date-time, or a date (read in `TIME_ZONE`); answers use ISO 8601 with the offset of `TIME_ZONE`. Points with poor accuracy (worse than 500 m by default) are left out of distances and stays.

Wherebook records points when the phone moves, and may record nothing while it stays put (for example overnight in the coarse recording mode). A stay therefore lasts until the first point somewhere else. A gap in recording (the phone was off) looks the same as a stay.

## Where the backup files are read from

Set `STORAGE` to one of:

| `STORAGE` | Settings |
| --- | --- |
| `s3` | S3-compatible storage: Cloudflare R2, AWS S3, MinIO… `S3_ENDPOINT` (e.g. `https://<account>.r2.cloudflarestorage.com`), `S3_BUCKET`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY`, optional `S3_REGION` (default `auto`) and `S3_VIRTUAL_HOSTED_STYLE=true` for virtual-hosted URLs. A read-only key is enough |
| `gdrive` | The Google Drive folder that Wherebook's automatic backup writes to. `GDRIVE_FOLDER_ID` and either `GDRIVE_SERVICE_ACCOUNT_JSON` or `GDRIVE_CLIENT_ID` + `GDRIVE_CLIENT_SECRET` + `GDRIVE_REFRESH_TOKEN` (see below) |
| `r2` | Workers only: an R2 bucket bound as `BACKUP_BUCKET`. No keys needed |

`BACKUP_PREFIX` is the folder of the files inside the bucket (e.g. `wherebook/`); empty means the top level. Only files named like `2026-12.json.gz` (or `.json`) directly in that folder are read.

### Google Drive

Wherebook signs in to Drive with the `drive.file` scope, so only Wherebook itself can see the files it creates through its own sign-in. Give the server access by sharing the folder:

1. In Google Cloud, create a project (or use one you have), enable the **Google Drive API**, and create a **service account**. Create a JSON key for it.
2. In Google Drive, share the Wherebook backup folder (default name `Wherebook`) with the service account's e-mail address as **Viewer**.
3. Set `GDRIVE_FOLDER_ID` to the ID at the end of the folder's URL (`https://drive.google.com/drive/folders/<ID>`) and `GDRIVE_SERVICE_ACCOUNT_JSON` to the whole JSON key.

The service account can only see what is shared with it. Instead of a service account you can use an OAuth client of your own and a refresh token for your account with the `drive.readonly` scope (`GDRIVE_CLIENT_ID`, `GDRIVE_CLIENT_SECRET`, `GDRIVE_REFRESH_TOKEN`). While the OAuth consent screen is in "Testing", Google expires such refresh tokens after 7 days, so the service account is the easier choice.

## Running as a container

```sh
docker run --rm -p 8080:8080 \
  -e STORAGE=s3 -e S3_ENDPOINT=... -e S3_BUCKET=... -e S3_ACCESS_KEY_ID=... -e S3_SECRET_ACCESS_KEY=... \
  -e TIME_ZONE=Asia/Tokyo -e MCP_AUTH_TOKEN=$(openssl rand -hex 32) \
  ghcr.io/nasa9084/wherebook-mcp:0.1.1
```

The MCP endpoint is `http://<host>:8080/mcp` (Streamable HTTP, stateless); `/healthz` answers `ok`.

| Variable | Default | |
| --- | --- | --- |
| `PORT` / `HOST` | `8080` / `0.0.0.0` | Where to listen |
| `MCP_PATH` | `/mcp` | Path of the MCP endpoint |
| `MCP_AUTH_TOKEN` | (none) | If set, requests must send `Authorization: Bearer <token>` |
| `TIME_ZONE` | `UTC` | IANA time zone for dates and answers |
| `LIST_CACHE_SECONDS` | `60` | How long the file list is reused. Decoded months are cached in memory until the file changes |

The server has no OAuth. claude.ai needs OAuth (or no authentication at all) for a custom connector, so put it behind something that provides it, for example Cloudflare Tunnel with Cloudflare Access and an MCP Server Portal, or use the Workers version. `deploy/kubernetes.yaml` is an example for Kubernetes.

Images are published to `ghcr.io/nasa9084/wherebook-mcp`. To release, set `version` in `package.json` and run the `mcp-release` workflow on main (Actions → mcp-release → Run workflow): it tests, pushes the image `<version>` and tags the commit `mcp-v<version>`. Every change on main also publishes `sha-<commit>` (`mcp.yml`).

## Deploying to Cloudflare Workers

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/nasa9084/wherebook/tree/main/mcp)

The button copies this folder to a repository of your own, creates the KV namespace (`OAUTH_KV`) and the R2 bucket (`BACKUP_BUCKET`), and asks for `OWNER_PASSWORD`. By hand:

```sh
cd mcp
npm ci
npx wrangler kv namespace create OAUTH_KV   # put the id in wrangler.jsonc
npx wrangler r2 bucket create wherebook-backup
npx wrangler secret put OWNER_PASSWORD
npx wrangler deploy
```

Then add `https://<your worker>/mcp` as a custom connector in claude.ai (Settings → Connectors). When it connects, the Worker shows a page asking for `OWNER_PASSWORD`; after that the connector stays signed in (an access token lasts an hour and is refreshed; the grant ends after 30 days without use). Ten wrong passwords from one address lock it out for 15 minutes.

Settings are `vars` in `wrangler.jsonc` and secrets:

- `STORAGE` is `r2` by default. Put Wherebook's backups in the bucket (Wherebook's S3-compatible backup destination, with an R2 API token), and set `BACKUP_PREFIX` if they are in a folder.
- For Google Drive, set `STORAGE` to `gdrive` and add the secrets `GDRIVE_FOLDER_ID` and `GDRIVE_SERVICE_ACCOUNT_JSON` with `wrangler secret put`. For other S3-compatible storage, `STORAGE=s3` and the `S3_*` secrets.
- `TIME_ZONE` (default `Asia/Tokyo` in `wrangler.jsonc`).

The OAuth server is [`@cloudflare/workers-oauth-provider`](https://github.com/cloudflare/workers-oauth-provider). It supports dynamic client registration and Client ID Metadata Documents, which claude.ai uses. Everyone who knows the password can read the whole history, so use a long random one.

## Development

```sh
npm ci
npm test            # unit tests, including the MCP protocol and the storage clients
npm run typecheck   # Node and Worker code
npm run build && STORAGE=... npm start
npx wrangler dev    # the Worker, with local KV and R2 (put a password in .dev.vars)
```

The code is in `src/core` (backup format, time zones, the analysis and the MCP tools), `src/storage` (the stores), `src/node` (the container entry point) and `src/worker` (the Worker entry point and its sign-in page). The core uses only Web APIs so both runtimes share it.
