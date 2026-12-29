# matinee-deb

Debian and Ubuntu packaging for [Matinee](https://github.com/getmatinee/matinee). Targets Debian 12 (bookworm), Debian 13 (trixie) and Ubuntu 24.04 (noble) on amd64 and arm64, for people who prefer native packages over the container deployment.

Each build produces a `matinee-server` package (the Go backend on port 8080, with Matinee's patched FFmpeg bundled under `/usr/lib/matinee/ffmpeg`) and a `matinee-web` package (the web interface with a bundled Node.js runtime, port 3000).

The bundled FFmpeg is a hard requirement, not a convenience: Matinee's transcode throttle relies on the pause patch from [matinee-ffmpeg](https://github.com/getmatinee/matinee-ffmpeg), which no distro ffmpeg carries. The recipe and patches are maintained in that repository; here it is only built and shipped inside matinee-server under a private prefix.

Unlike the Enterprise Linux packages, everything links shared against the distro codec libraries and resolves through `${shlibs:Depends}`. That per-suite dependency resolution is the reason every suite gets its own build, and package versions carry a suite suffix (`2.3.0-1~bookworm`) so the file names stay distinct.

## Building

### Prerequisites

- podman 4 or newer on the build host.
- For cross-building arm64 on amd64: qemu-user-static with binfmt registration. Verify it with `podman run --rm --arch arm64 docker.io/library/alpine uname -m`, which must print `aarch64`.
- Network access. The build downloads Go modules, npm packages and the pinned Node.js tarball.
- Roughly 10 GB of free disk for the build container images, sources and caches.

### Usage

```
./build.sh --tag v2.3.0 --suite bookworm --arch amd64
./build.sh --source /path/to/matinee --suite noble --arch arm64
./build.sh --source local
```

`--tag` clones the tag from GitHub; `--source` builds from a local checkout instead, and the keyword `local` resolves to the workspace this repository sits in. Without either flag the tag `v$(cat VERSION)` is built. `--suite` accepts `bookworm` (the default), `trixie` and `noble`; `--arch` accepts `amd64` and `arm64` and defaults to the host architecture.

Tunables:

| Variable | Where | Default | Effect |
|----------|-------|---------|--------|
| `NODE_VERSION` | build.sh environment | 24.21.0 | Node.js runtime bundled into matinee-web |
| `FFMPEG_REF` | fetch-source.sh environment | `7d045d82b547a1fbaa85a1d51e982a18f5f2f90a` | Reviewed matinee-ffmpeg commit for `--tag` builds |
| `REPO_BASE` | fetch-source.sh environment | `https://github.com/getmatinee` | base URL the component repos are cloned from |

The Go toolchain is pinned as the `GO_VERSION` build argument in `containers/Containerfile` and is not plumbed through build.sh; edit the Containerfile to change it.

### Build times and the ffmpeg cache

The first build per suite/arch compiles the patched FFmpeg, which takes hours natively and far longer under qemu; later builds finish in minutes. The result lands in `cache/` as `matinee-ffmpeg-<version>-<key>-<suite>-<arch>.tar.zst`, where `<key>` is the first eight characters of a SHA-256 over the matinee-ffmpeg build script, `common.sh`, `versions.env` and the patch series, so the cache invalidates itself whenever any ffmpeg input changes. Delete the tarball to force a rebuild.

Neither `cache/` nor `SOURCES/` is pruned automatically: superseded ffmpeg tarballs (about 25 MB each) and old Node tarballs accumulate until you remove them by hand.

### Verification

Packages land in `out/<suite>-<arch>/`, for example:

```
out/bookworm-amd64/matinee-server_2.3.0-1~bookworm_amd64.deb
out/bookworm-amd64/matinee-web_2.3.0-1~bookworm_amd64.deb
```

1. Check the server entrypoint: `dpkg -c out/bookworm-amd64/matinee-server_*.deb | grep libexec` must list `/usr/libexec/matinee/matinee-server`.
2. After installing on a target machine, run `/usr/lib/matinee/ffmpeg/bin/ffmpeg -version | head -1`; the banner must mention Matinee.

When a build fails, the unpacked source tree and the dpkg-buildpackage debris stay in `build-area/` for inspection, together with the `.changes` and `.buildinfo` files of a successful run. Inspect it before rerunning, because build.sh removes `build-area/` at the start of every run.

### CI and releases

`.github/workflows/build.yml` runs on pushes to `dev` and `main`, on pull requests to `dev`, on `v*` tags and by hand. It runs the same build.sh over the full matrix, bookworm, trixie and noble on amd64 and arm64, with the arm64 jobs on native `ubuntu-24.04-arm` runners. The ffmpeg cache travels through actions/cache with a per-run key and a restore-keys prefix, so every job restores the newest cache and saves an updated one. A branch build packages the release named in `VERSION` and keeps the result as a workflow artifact, so the tag of that release must exist in matinee-server and matinee-web. Every run then installs the packages in fresh systemd containers with `tests/install.sh`, creates an account and plays media, once on SQLite and once on PostgreSQL. `sudo tests/install.sh bookworm out` runs the same test on your own build and needs Podman. On a tag push, the release job attaches the DEBs and a `SHA256SUMS` file to the GitHub release. The release sequence is described under Versioning.

The packages on the GitHub release are not signed. build.sh runs `dpkg-buildpackage -us -uc`, and the workflow has no signing step. The release carries `provenance.jsonl`, which proves that this workflow built the files, and the package repository checks it before it publishes them.

## Installing

The package repository <https://repo.swissmakers.ch/matinee/> has the same packages with signed metadata and updates through `apt upgrade`. For Debian 13, and with `bookworm` or `noble` instead of `trixie` for Debian 12 and Ubuntu 24.04:

```
install -d /etc/apt/keyrings
curl -fsSL -o /etc/apt/keyrings/matinee.asc https://repo.swissmakers.ch/matinee/matinee.asc
curl -fsSL -o /etc/apt/sources.list.d/matinee.sources https://repo.swissmakers.ch/matinee/trixie.sources
apt update
apt install matinee-server matinee-web
```

To install the files of a release or of your own build instead:

```
apt install ./matinee-server_*.deb ./matinee-web_*.deb
```

Point `MEDIA_PATH` in `/etc/matinee/matinee.conf` at your media directory, then:

```
systemctl enable --now matinee-server matinee-web
```

The server creates its embedded SQLite database at `/var/lib/matinee/matinee.db` on first start.

Change detection follows a media directory on a local disk with one inotify watch per folder, counted against `fs.inotify.max_user_watches` of the `matinee` user. Kernels 5.11 and newer size that limit from the RAM, and the package does not change it. When the admin banner reports that a library ran out of watches, raise the limit as described in [DEPLOYMENT.md](https://github.com/getmatinee/matinee/blob/main/docs/DEPLOYMENT.md#troubleshooting). NFS and SMB mounts are compared every few minutes instead and need no watches.

The web interface listens on port 3000 and talks to the API on port 8080. Open both in your firewall, or route `/api` to 8080 and everything else to 3000 behind a reverse proxy.

The server announces itself on the local network with multicast DNS, so the phone and TV apps offer it on their connect screen without an address. The announcement needs UDP port 5353 inbound. Allow it in ufw:

```
ufw allow 5353/udp
```

The command assumes ufw is active, and prints `Rule added` and `Rule added (v6)`. With another firewall, allow inbound UDP to port 5353. To switch the announcement off instead, open **Server settings -> General -> Home network** in the web interface.

Both services run as the `matinee` system user; data lives in `/var/lib/matinee` (including the SQLite database `matinee.db` and its WAL files `matinee.db-wal` and `matinee.db-shm`) and caches in `/var/cache/matinee`. The media directory must be readable by that user. NVIDIA transcoding needs the proprietary driver installed. VAAPI and Intel Quick Sync need `video` and `render` group access for the matinee user, which the service unit already grants. Quick Sync is available in the amd64 packages only.

The service unit sets `ProtectHome=read-only`, so a media library under `/home` can be scanned and played but never receives NFO or artwork writeback. To lift that, create a drop-in with `systemctl edit matinee-server` containing:

```
[Service]
ProtectHome=off
```

The DEB and RPM packages ship the same unit, so this applies to both.

## Optional PostgreSQL backend

Matinee runs on its embedded SQLite database by default. Use PostgreSQL 15 or newer (18 recommended) instead when you already operate PostgreSQL or when the database should live on an external database server. Exactly one Matinee instance is active against a given database at any time. An active/passive standby setup is described in the database reference. The full reference for `DATABASE_URL` and `migrate-db` is [docs/DATABASE.md](https://github.com/getmatinee/matinee/blob/main/docs/DATABASE.md).

### Provisioning a local PostgreSQL server

Prerequisites:

- matinee-server is installed.

Procedure:

1. Install the server: `apt install postgresql`.
2. Provision the Matinee role and database: `matinee-db-setup`.

Verification:

```
psql "$(grep '^DATABASE_URL=' /etc/matinee/matinee.conf | cut -d= -f2-)" -c 'select 1'
```

The query must return `1`. The Debian and Ubuntu default `pg_hba.conf` already allows local scram password logins, so this normally works without edits; if it fails with an authentication error, check the `host` lines for `127.0.0.1/32` and `::1/128` in the cluster's `pg_hba.conf` and reload PostgreSQL after fixing them. `matinee-db-setup` writes a URL with the host `localhost`, which can resolve to either address. If you have existing SQLite data to keep, continue with the migration procedure below before restarting matinee-server; otherwise restart it now.

`matinee-db-setup` creates the `matinee` role and database, generates a random password and writes `DATABASE_URL` into `/etc/matinee/matinee.conf` (mode 0640, root:matinee), which is the only place the password is stored. It requires the PostgreSQL server to be running and refuses versions older than 15. If the role already exists, it leaves the password unchanged and tells you to set `DATABASE_URL` yourself.

To rotate the password:

1. Set a new one: `sudo -u postgres psql -c "ALTER ROLE matinee PASSWORD 'new-password'"`.
2. Update the password inside `DATABASE_URL` in `/etc/matinee/matinee.conf`.
3. Restart: `systemctl restart matinee-server`.

### Moving data between SQLite and PostgreSQL

The procedure, its rollback and the package values for every step are in [migrate-db: moving between the backends](https://github.com/getmatinee/matinee/blob/main/docs/DATABASE.md#migrate-db-moving-between-the-backends). Stop the server with `systemctl stop matinee-server` before the copy and start it with `systemctl start matinee-server` afterwards. Run the command as the `matinee` user, because as root it creates files under `/var/lib/matinee` that the service can no longer write. `sudo` starts it without the service environment, so it needs both flags. It prints one line per copied table:

```
sudo -u matinee /usr/libexec/matinee/matinee-server migrate-db \
    --from sqlite:///var/lib/matinee/matinee.db \
    --to "$(grep '^DATABASE_URL=' /etc/matinee/matinee.conf | cut -d= -f2-)"
```

To move back to SQLite, move `/var/lib/matinee/matinee.db` and its `matinee.db-wal` and `matinee.db-shm` files aside, swap the two URLs, and comment `DATABASE_URL` out in `/etc/matinee/matinee.conf` before you start the server.

### Using a remote PostgreSQL server

Skip `matinee-db-setup`. Create the role and an empty database on the remote server yourself, then set in `/etc/matinee/matinee.conf`:

```
DATABASE_URL=postgres://matinee:password@db.example.com:5432/matinee?sslmode=require
```

Keep `sslmode=require` for every connection that leaves the machine. Restart matinee-server afterwards. The migration above works unchanged with this URL.

## Backup

`/var/lib/matinee` also holds the metadata cache, branding and plugins, so it belongs in every backup regardless of the database backend.

With the SQLite backend:

1. Stop the server: `systemctl stop matinee-server`.
2. Copy `/var/lib/matinee/matinee.db`, and `matinee.db-wal` and `matinee.db-shm` if they exist.
3. Start the server: `systemctl start matinee-server`.

With the PostgreSQL backend, dump the database while the server keeps running:

```
sudo -u postgres pg_dump matinee > backup.sql
```

## Removing

Before removing the package or restoring a backup, keep a protected copy of `/etc/matinee/matinee.conf` together with the matching database backup. Matinee derives the encryption key for the stored metadata provider keys, the SMTP password, the invite codes and the two-factor secrets of every account from `JWT_SECRET`. Restoring the database with a different secret invalidates sessions, leaves those values unreadable and locks out every account that signs in with two factors.

`apt remove matinee-server matinee-web` removes the programs and keeps the configuration, the caches and all data.

`apt purge matinee-server` also deletes the configuration file and the data the server regenerates on its own:

- `/etc/matinee/matinee.conf`, which holds `JWT_SECRET` and, with the PostgreSQL backend, the only copy of the database password
- `/var/cache/matinee`, which holds the HLS and download caches
- `/var/lib/matinee/cuda-cache`
- `/var/lib/matinee/metadata/trickplay` and `/var/lib/matinee/metadata/thumbs`

Purge keeps the rest of `/var/lib/matinee`: the SQLite database `matinee.db` with its `matinee.db-wal` and `matinee.db-shm` files, the installed plugins, the branding, and the downloaded artwork under `metadata`. Delete `/var/lib/matinee` by hand to remove them.

## Repository layout

| Path | Contents |
|------|----------|
| `debian/` | Control, rules, maintainer scripts, units and config |
| `build.sh` | Entry point, runs everything in podman containers |
| `tests/` | The install test. `install.mjs` is the same file in the other packaging repositories |
| `fetch-source.sh` | Sources from a tag of the matinee-server and matinee-web repositories plus the pinned matinee-ffmpeg commit, or from a local workspace. It also copies matinee-web's `scripts/fetch-node.sh` to `SOURCES/`, which downloads the Node.js tarball and checks it against the release `SHASUMS256.txt` |
| `containers/` | The build container definition, parameterized by suite |

The cached patched-FFmpeg stage runs `build-debian.sh` from the matinee-ffmpeg checkout; ffmpeg versions, patches and build flags live in that repository, not here.

## Versioning

The package version always comes from `matinee-server/internal/product/product.go` in the fetched sources, so this repo cannot drift from the product. `VERSION` here only pins the default tag for local builds. build.sh rewrites the first `debian/changelog` entry to `<version>-1~<suite>`, so the Debian revision is always 1 and a packaging-only change needs a new upstream version or a change to that line in build.sh. A release tags matinee-server and matinee-web with the same vX.Y.Z first, then this repo is tagged alike and CI builds from that tag; the default `FFMPEG_REF` pins the reviewed FFmpeg commit. Update that pin only after validating a replacement build.

## Support the project

Matinee is free software. You can support its maintenance through [GitHub Sponsors](https://github.com/sponsors/getmatinee) or [Ko-fi](https://ko-fi.com/matinee). Building the apps from source is free of charge. The phone and tablet apps cost CHF 3 once in the Apple App Store and on Google Play, and the TV app is free of charge. See [Support the project](https://github.com/getmatinee/matinee#support-the-project).

## License

AGPL-3.0-or-later, like Matinee itself. The bundled FFmpeg build is GPL-3.0-or-later (GPL with the version3 option, no nonfree components); the matinee-server package carries both licenses in `debian/copyright` and stays redistributable.
