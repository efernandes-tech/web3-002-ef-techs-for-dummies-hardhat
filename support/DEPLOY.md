# Deploy: CapRover via GHCR images

The image is built locally with Docker, pushed to GHCR (private repo), and
CapRover deploys it by image name. The image lives outside the VPS, so a
Docker prune on the server can no longer cause "No such image".

Prerequisite: Docker Desktop running locally.

## Flow (default)

```bash
support/deploy.sh            # prompts before production deploy
support/deploy.sh --yes      # skips the prompt
support/deploy.sh --no-push  # build only, no push/deploy
```

Steps the script runs, in order:

1. `npm run lint` in `frontend/vite`
2. `npm audit --audit-level=high` in `frontend/vite`
3. `docker build` with two tags:
   `ghcr.io/<user>/ef-pet-dex-catalog:<commit-sha>` and `:latest`
4. `docker login ghcr.io` (PAT via `--password-stdin`, never argv)
5. `docker push` of both tags
6. Confirmation prompt, then
   `caprover deploy --imageName <sha-tag>` using the **app token** (not the
   master password)

## Rollback

Redeploy an old tag (the image is still in GHCR, even if pruned on the VPS):

```bash
support/deploy.sh --image <old-sha> --yes
```

A bare tag is expanded to `ghcr.io/<user>/ef-pet-dex-catalog:<tag>`.
Find old SHAs with `docker pull` + `docker images`, or in the GHCR package
page on GitHub.

## Fallback (old tarball flow)

```bash
support/deploy.sh --tarball
```

Tars `frontend/vite` and uploads it; CapRover builds on the VPS. Use only if
the image flow is broken (e.g. GHCR outage).

## Vite env vars (VITE_*)

`.dockerignore` excludes `.env.*`. The script reads
`frontend/vite/.env.production`, collects `VITE_*` lines, and passes them as a
base64 build-arg (`VITE_ENV_FILE_B64`); the Dockerfile decodes it to
`.env.production` before `npm run build`. No env file enters the image as a
secret layer; `VITE_*` values are public anyway (they are inlined in the JS
bundle).

## One-time setup (outside the repo)

1. **Classic PAT** on GitHub with `read:packages` + `write:packages`.
2. **App token** per CapRover app: Deployment -> Enable App Token.
3. **Registry in CapRover**: Infrastructure -> Docker Registries -> Remote
   Registry:
   - Username: GitHub user (lowercase)
   - Password: the PAT
   - Domain: `ghcr.io` (host only, no `https://`)
   - Image Prefix: your GitHub user
   - Saving restarts Captain; that is normal.
4. Test credentials before blaming CapRover:
   `printf '%s' "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USER" --password-stdin`

## Secrets

- Tokens live in the repo-root `.env` (git-ignored) or your shell env.
- Docker login uses `--password-stdin`.
- The CapRover CLI has no stdin/env option for the app token, so the script
  passes `--appToken "$CAPROVER_APP_TOKEN_..."` with the value from the env
  var. It never appears in the script, shell history, or logs.
- The script never creates or edits `.env`; you own the values.
