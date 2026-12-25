# OpenRGB GUI for Unraid

[OpenRGB](https://openrgb.org/) 1.x in a container: the OpenRGB GUI in your browser (noVNC)
and an always-on OpenRGB SDK server so other OpenRGB instances, Home Assistant, scripts and SDK
clients can reach it.

Image: `bluscream1/openrgb-gui-unraid` on Docker Hub (tags below). A copy is pushed to
`ghcr.io/bluscream/openrgb-gui-unraid`, which is only pullable once that package is public.

Fork of [cajuncoding/OpenRGB-GUI-Unraid](https://github.com/cajuncoding/OpenRGB-GUI-Unraid)
(itself based on [swensorm/openrgb-docker](https://github.com/swensorm/openrgb-docker)). Changes
in this fork:

- OpenRGB 1.x, selectable at build time: `latest`, `beta`, `alpha`, an exact tag or a commit.
- Debian 13 (trixie) base with Qt 6.8, matching OpenRGB's trixie packages and plugin API 5
  plugins built for trixie.
- Unprivileged by default (`nobody:users`); device passthrough is opt-in.
- Plugins from URLs (`.so` or `.deb`) and from a drop-in folder, with the libraries common
  plugins need (Hardware Sync, Effects, audio).
- Container-friendly startup: OpenRGB's blocking "I2C interfaces failed" and "resize zones"
  dialogs are pre-dismissed so plugins load without anyone opening the GUI.

## Image tags

| Tag | Meaning |
| :--- | :--- |
| `1.1-<rev>` (e.g. `1.1-0a1b2c3`) | Immutable: OpenRGB 1.1 built from this repo's commit `<rev>`. Pin deployments to this. `build.sh --push` (and a pushing workflow run) refuses to overwrite one that holds another image, stops if a registry lookup fails, and refuses a commit that is not on a remote branch. A retry after a half-finished push skips registries that already hold this exact build. |
| `1.1` | Newest image build of OpenRGB 1.1 |
| `latest` / `beta` / `alpha` | Newest build of that channel (moves only when that channel is built by name) |

## Ports and settings

| Port | Purpose |
| :--- | :--- |
| 5800 | Web GUI (noVNC): `https://SERVER:5800/` with `SECURE_CONNECTION=1` (recommended), else `http://` |
| 5900 | VNC, **off by default** (`VNC_LISTENING_PORT=-1`); noVNC does not need it |
| 6742 | OpenRGB SDK server (no authentication: see Security) |

| Variable | Default | Meaning |
| :--- | :--- | :--- |
| `OPENRGB_SERVER_PORT` | `6742` | SDK server port inside the container (map the same container port) |
| `OPENRGB_SERVER_HOST` | `auto-bridge` | SDK server bind address. `auto-bridge`: the container's Docker network address (published port works, `127.0.0.1` and so the Tailscale hook's node do not), resolved on every start; meant for one bridge network. With `--network host`/`none` it finds no address and OpenRGB won't start: set `0.0.0.0` there. With several networks it takes the first address; set the right one explicitly. `0.0.0.0`: all addresses; `127.0.0.1`: only inside the container |
| `PLUGIN_URLS` | *(empty)* | Pipe-delimited https `.so`/`.deb` URLs, each optionally pinned with `#sha256=<hex>`. Empty: the official Effects plugin for the image's OpenRGB version. `none`: no downloads. |
| `OPENRGB_INITIAL_PROFILE` | | Profile to load at start |
| `OPENRGB_LOGLEVEL` | `verbose` | OpenRGB log level shown in the container log (`verbose` lists each plugin load) |
| `OPENRGB_EXTRA_ARGS` | | Extra `openrgb` arguments, split like a shell (quotes group words, nothing is evaluated) |
| `OPENRGB_KEEP_LOGS` | `20` | OpenRGB log files kept in `/config/xdg/config/OpenRGB/logs` |
| `OPENRGB_PLUGIN_WATCHDOG` | `120` | Seconds after start to warn in the log if no plugin loaded (a dialog is probably open); `0` disables |
| `PLUGIN_DOWNLOAD_TIMEOUT` | `180` | Seconds per plugin download, retries included. Two sources with the same file name: the first wins, the rest are skipped |
| `OPENRGB_NOAUTOCONNECT` | `1` | Pass `--noautoconnect` (don't connect to other local OpenRGB servers) |
| `OPENRGB_HIDE_I2C_WARNING` | `1` | Pre-dismiss the I2C warning dialog |
| `OPENRGB_SKIP_ZONE_CHECKS` | `1` | Skip the modal "unconfigured zones" dialog after detection |
| `SECURE_CONNECTION` | `0` | `1`: serve the web GUI over HTTPS (self-signed cert in `/config/certs`, replaceable) |
| `WEB_AUTHENTICATION` / `WEB_AUTHENTICATION_USERNAME` / `WEB_AUTHENTICATION_PASSWORD` | `0` / / | Login page for the web GUI; needs `SECURE_CONNECTION=1` |
| `WEB_LOCALHOST_ONLY` | `0` | `1`: web GUI reachable only from inside the container (e.g. only through Tailscale Serve) |
| `VNC_PASSWORD` | | Password for VNC (and the web GUI when web authentication is off) |
| `WEB_LISTENING_PORT` / `VNC_LISTENING_PORT` | `5800` / `-1` | GUI ports inside the container (`-1` disables) |
| `USER_ID` / `GROUP_ID` / `SUP_GROUP_IDS` | `99` / `100` / | User, group and extra groups OpenRGB runs as |
| `UMASK` | `0077` | Files in `/config` (plugin settings hold tokens) are private to the app user |
| `TZ` | | Time zone for log timestamps, e.g. `Europe/Berlin` |

Every other [jlesage/baseimage-gui](https://github.com/jlesage/docker-baseimage-gui) variable
(`DISPLAY_WIDTH`, `DARK_MODE`, …) works too.

`/config` holds everything: settings and profiles in `/config/xdg/config/OpenRGB/`, plugins in
`/config/xdg/config/OpenRGB/plugins/`, the drop-in folder `/config/plugins/`, the plugin
manifest `/config/.openrgb-plugins.tsv` and removed plugins in `/config/plugins-removed/`.

The image has a Docker `HEALTHCHECK` (`/healthcheck.sh`): a real SDK protocol handshake on the SDK
port plus a request to the web GUI. Run with `--restart=unless-stopped`.

## Security

- **Web GUI**: whoever reaches it controls OpenRGB, can install plugins (native code) and read
  plugin settings (tokens). Turn on `SECURE_CONNECTION=1` and `WEB_AUTHENTICATION=1` with a
  `WEB_AUTHENTICATION_USERNAME`/`WEB_AUTHENTICATION_PASSWORD`; the URL becomes `https://`.
- **VNC** is disabled by default. If you enable it, set `VNC_PASSWORD` and don't map it to host
  port 5900 on Unraid: VMs take VNC ports from 5900 upward.
- **SDK server (6742)**: the OpenRGB protocol has no authentication. Publish it only on a trusted
  network, bind the host side to one address (`-p 192.168.1.10:6742:6742`), or set
  `OPENRGB_SERVER_HOST=127.0.0.1` and drop the port mapping when only plugins use it. The default
  `auto-bridge` keeps it off the container's own Tailscale node (see Tailscale).
- **Secrets and plugins**: `WEB_AUTHENTICATION_PASSWORD` and `VNC_PASSWORD` are removed from
  OpenRGB's environment before it starts, so plugins do not inherit them. They are not hidden
  from plugin code, though: the base image's other services (web auth, Xvnc, window manager) run
  as the same user and keep both in their environment, readable via `/proc`. Only install plugins
  you trust.

## Plugins

Two ways, both checked on every start:

1. **`PLUGIN_URLS`**: `https://…/A.so#sha256=…|https://…/B_Trixie_amd64.deb`. A `.deb`'s plugin
   `.so` is extracted. Only https is accepted, downloads time out, files are written atomically,
   and a non-ELF result is refused. With `#sha256=<hex>` (hash of the downloaded file) a
   mismatching download is refused. A file already installed from the same URL is kept; change
   the URL (e.g. a new release) to update.
2. **Drop-in folder**: copy `.so` files to `/config/plugins/` (Unraid:
   `/mnt/user/appdata/openrgb/plugins/`). The installed copy mirrors the drop-in on every start,
   including downgrades.

Both are tracked in `/config/.openrgb-plugins.tsv`. When a URL leaves `PLUGIN_URLS`, is replaced
by another version, or a drop-in file is deleted, its installed plugin is moved to
`/config/plugins-removed/<timestamp>/` on the next start, so no stale version keeps loading.
Plugins copied into the plugin folder by hand are never touched. To disable a plugin, uncheck it in
Settings → Plugins or remove its source.

Plugins must target OpenRGB 1.x (plugin API 5, Qt 6). Linux builds made on or for Debian trixie
(Qt 6.8) load; Qt 5 builds (OpenRGB 0.9 era) are skipped with a warning in the log. Check what
loaded with `docker logs OpenRGB | grep PluginManager`.

## Device access

The container needs no devices for the GUI and SDK server; it then shows only network devices
(e.g. ESPHome, other SDK servers, plugin devices). For local hardware:

- **SMBus (RAM, motherboard, some GPUs)**: on Unraid add to `/boot/config/go`:

  ```sh
  modprobe i2c-dev
  modprobe i2c-piix4   # AMD; Intel: modprobe i2c-i801
  ```

  then pass each bus: `--device /dev/i2c-0 --device /dev/i2c-1 …` (`ls /dev/i2c-*`). i2c bus
  numbers are stable across reboots as long as the same modules load.
- **USB / HID controllers**: `--device /dev/hidraw0` snapshots one node, and hidraw numbers and
  USB device nodes change on replug or reboot. More robust Extra Parameters:

  ```text
  --device-cgroup-rule='c 189:* rmw' --device-cgroup-rule='c <HIDRAW_MAJOR>:* rmw'
  -v /dev/bus/usb:/dev/bus/usb -v /run/udev:/run/udev:ro --device /dev/hidraw0 --device /dev/hidraw1
  ```

  The cgroup rules allow every USB (major 189) and hidraw node, the `/dev/bus/usb` bind follows
  replugged USB devices, and `/run/udev` lets hidapi enumerate. `<HIDRAW_MAJOR>` is dynamic: read
  it with `awk '$2=="hidraw"{print $1}' /proc/devices`. hidraw nodes still have to be listed
  (`ls /dev/hidraw*`) because `/dev` has no hidraw directory to bind, and hotplug events reach a
  bridge-networked container unreliably (netlink is per network namespace); after replugging a
  device, restart the container.
- **Permissions**: these nodes are `root:root 0600`. Instead of `USER_ID=0` (a root GUI), give
  them a group on the host. The image ships OpenRGB's udev rules, but they use
  `TAG+="uaccess"`, which does nothing without a desktop login. On Unraid, extract a group-based
  copy once and install it from `/boot/config/go`:

  ```sh
  # once:
  docker run --rm --entrypoint cat bluscream1/openrgb-gui-unraid:latest \
      /usr/lib/udev/rules.d/60-openrgb.rules \
    | sed 's/TAG+="uaccess"/GROUP="users", MODE="0660"/' > /boot/config/60-openrgb.rules
  # in /boot/config/go:
  cp /boot/config/60-openrgb.rules /etc/udev/rules.d/ && udevadm control --reload && udevadm trigger
  ```

  With `GROUP_ID=100` (users) the default `nobody:users` user can then open the devices.
  `--privileged` is a last resort, not a requirement.

See OpenRGB's [udev / permissions notes](https://openrgb.org/udev.html) and
[supported devices](https://openrgb.org/devices.html).

## Choosing the OpenRGB version

`OPENRGB_VERSION` (build arg) is resolved by [`scripts/resolve-openrgb.sh`](scripts/resolve-openrgb.sh),
shared with [Bluscream/unraid-openrgb](https://github.com/Bluscream/unraid-openrgb):

| Selector | Resolves to | Installed from |
| :--- | :--- | :--- |
| `latest` (default) | highest stable `release_*` version on Codeberg with a trixie amd64 `.deb` | official trixie `.deb` |
| `beta` | highest version incl. `release_candidate_*` (equals `latest` when none is newer) | official trixie `.deb` |
| `alpha` | newest `master` commit with a GitLab CI build (Codeberg `master` head if GitLab is unreachable) | built from source at that commit |
| `release_1.1`, `1.1`, `1.0rc2` | that release | official trixie `.deb` |
| commit hash (7–40 hex) | the release built from it, else that commit | `.deb` or source build |

`OPENRGB_BUILD=auto|deb|source` forces the method. Upstream marks candidates only by tag name.
GitLab rate-limits anonymous API calls; pass a `read_api` token as `GITLAB_TOKEN` (build secret
`gitlab_token`) if `alpha`/commit lookups fail.

The image records what it got: labels `org.openrgb.version`, `org.openrgb.tag`,
`org.openrgb.commit`, `org.openrgb.requested` (the selector), `org.openrgb.pin` (the exact
tag/commit built), `org.opencontainers.image.revision`/`created`/`version`, and
`/usr/share/openrgb-container/build.env` inside the image (including the `.deb`'s sha256).

### Download verification

Upstream publishes no checksums or signatures, so [`checksums.txt`](checksums.txt) pins the
sha256 of every file the build downloads (OpenRGB `.deb`, hidapi-hotplug packages, default
Effects plugin, Tailscale tarball). An asset missing from the list fails the build unless `ALLOW_UNVERIFIED=1`; the
log then prints its hash to add. A listed asset with another hash always fails. This includes
the default Effects plugin; `REQUIRE_DEFAULT_PLUGIN=1` (`--build-arg`; `build.sh --push` and a
pushing workflow run set it) also fails a stable build when Codeberg lists no plugin for it. Building a new OpenRGB release means adding its
lines (the `.deb` and the plugin) first:

```sh
curl -fsSLO https://codeberg.org/OpenRGB/OpenRGB/releases/download/release_X.Y/openrgb_X.Y_amd64_trixie_<sha>.deb
sha256sum openrgb_X.Y_amd64_trixie_<sha>.deb >> checksums.txt
```

## Build and publish

```sh
./build.sh                       # latest -> openrgb-gui-unraid:1.1, :1.1-<rev>, :latest
./build.sh beta                  # adds :beta
OPENRGB_VERSION=alpha GITLAB_TOKEN=… ./build.sh
./build.sh latest --push         # also push to GHCR and Docker Hub (docker login first)
./build.sh 1.0 --push --repo docker.io/me/openrgb   # explicit version: no channel tag moves
```

`build.sh` resolves the selector on the host, pins the build to the exact tag/commit, fills the
labels and fails if the resolve fails (`ALLOW_UNRESOLVED=1` builds unpinned without the fetch
layer cache). `--push` refuses a dirty checkout, so `:<version>-<rev>` always names a commit. If
your `docker` CLI talks to another machine, set `BUILD_CONTEXT` to the checkout path as that
machine sees it. A plain `docker build -f Dockerfile.gui --build-arg OPENRGB_VERSION=… .` works
too, without the version labels; add `--no-cache-filter fetch` when the selector is a moving one
(`latest`, `beta`, `alpha`), or the layer cache may serve an older build.

The GitHub workflow (`.github/workflows/build-docker.yml`) runs only on manual dispatch, with an
`openrgb_version` input and an optional push to GHCR. Its actions are pinned to commit SHAs.

## Updating

- **New image of the same OpenRGB**: pull the new `:<version>-<rev>` tag and change the
  template's Repository to it (Unraid's "update ready" only works for moving tags such as `:1.1`
  or `:latest`).
- **New OpenRGB release**: add its checksums, `./build.sh latest --push`, then repin.
- **Plugins**: change the URL in `PLUGIN_URLS` (or replace the drop-in file) and restart; the old
  file moves to `/config/plugins-removed/`.
- Settings and profiles live in `/config` and survive image changes.

## Troubleshooting

- **Plugins not loaded**: `docker logs OpenRGB | grep -E 'PluginManager|init-openrgb-plugins'`.
  A Qt 5 / plugin API 4 build is rejected by OpenRGB. "no plugin loaded …s after start" from the
  watchdog means a modal dialog is open: open the web GUI and close it. The watchdog runs only at log level
  verbose, debug or trace (4–6), since only those log plugin loads.
- **Container unhealthy**: `docker inspect --format '{{json .State.Health}}' OpenRGB`; the
  health check needs the SDK server to answer a protocol handshake.
- **Web GUI asks for a login you don't know**: the credentials are the
  `WEB_AUTHENTICATION_USERNAME`/`WEB_AUTHENTICATION_PASSWORD` variables (Unraid: Edit container,
  "Show more settings", the masked field).
- **Browser warns about the certificate**: expected with the self-signed cert; replace
  `/config/certs/web-privkey.pem` and `web-fullchain.pem` with your own, or use Tailscale Serve.
- **Devices missing after replug**: see Device access; restart the container.

## Unraid template

[`Bluscream/Unraid-Templates` → `openrgb-gui-unraid.xml`](https://github.com/Bluscream/Unraid-Templates):
unprivileged, restart `unless-stopped`, appdata `/mnt/user/appdata/openrgb`, HTTPS WebUI with
login on port 5800, SDK on 6742, no VNC port.

### Tailscale (Unraid's built-in hook)

The template ships the Tailscale fields **disabled**, preset for hostname `rgb`, HTTPS Serve of
the web port 5800, and state in `/var/lib/tailscale` mapped to its own appdata folder
(`/mnt/user/appdata/openrgb-tailscale`). Not under `/config`: the base image hands `/config` to
the app user on every start, which would let OpenRGB and every plugin read the node key. Before
enabling:

1. Delete any stale `rgb` machine in the Tailscale admin console (or the node becomes `rgb-1`).
2. Keep the `ORG_CMD=/init` variable: the hook replaces the entrypoint and starts `ORG_CMD`;
   without it the container exits with a working tunnel and no OpenRGB.
3. With `SECURE_CONNECTION=1`, set the template's Tailscale Serve target to
   `https+insecure://localhost` with Serve port `5800` (the hook appends `:<port>` to the target
   itself; Serve then accepts the self-signed cert), or turn
   `SECURE_CONNECTION` off and rely on Tailscale's HTTPS (then web authentication is off too).
4. To make the GUI reachable **only** through the tailnet, set `WEB_LOCALHOST_ONLY=1` and remove
   the 5800 host port; Serve still reaches it on `localhost`.
5. Enable "Use Tailscale", start, and open the login URL printed in the container log once.
   OpenRGB starts only after that login.
6. After that login the hook warns that the node key expires (180 days): disable key
   expiry for the `rgb` machine in the Tailscale admin console
   (https://login.tailscale.com/admin/machines), or the GUI drops off the tailnet until you log
   in again.

Result: `https://rgb.<tailnet>.ts.net/` (GUI). Reach the SDK via the Unraid host's tailnet name,
e.g. `<server>.<tailnet>.ts.net:6742` (the published port), not via `rgb`.

What the image does for the hook:

- **Tailscale is baked in** (pinned version, checksum in `checksums.txt`), so the hook skips its
  `apt-get` and its unverified download of the newest release on every container creation.
  The flip side: Tailscale updates only with a new image. For a Tailscale security fix, bump the
  version and its checksum line in `checksums.txt`, then `./build.sh latest --push` and repin.
  Because the binaries exist, the hook also skips its own package installs (`jq`, `iptables`,
  troubleshooting tools); `jq` is in the image because the hook needs it. Only userspace
  networking is tested; exit-node mode would also need `iptables` and `NET_ADMIN`.
- **Control socket outside `/run`**: the base image's `/init` empties `/run`, which used to delete
  tailscaled's socket. `/usr/bin/tailscale(d)` are wrappers using
  `/var/lib/tailscale-run/tailscaled.sock` (root-only), so `docker exec OpenRGB tailscale status`
  and `tailscale serve status` work.
- **No tailscaled log in appdata**: `TAILSCALE_LOG=false` is the image default (the hook would
  otherwise append to `/var/log/tailscaled` = `/config/log/tailscaled`, readable by the app user
  and never rotated). Set `TAILSCALE_LOG=true` to debug.
- **SDK not reachable through `rgb`**: userspace tailscaled forwards *every* tailnet port of the
  `rgb` node to the container's `127.0.0.1`, not only the Serve port. The SDK therefore binds
  only to the container's Docker network address (`OPENRGB_SERVER_HOST=auto-bridge`), which the
  published port reaches and `127.0.0.1` does not: `rgb.<tailnet>.ts.net:6742` is refused.
  Setting `OPENRGB_SERVER_HOST=0.0.0.0` brings that exposure back.
- **Port 5800 on the `rgb` tailnet IP**: for the same reason `https://<rgb tailnet IP>:5800/`
  answers directly (same login as Serve; the certificate is the self-signed one).

Defense in depth (tailnet policy, admin console → Access controls): allow only tcp:443 to the
node, e.g. tag it `tag:rgb` and grant `{"src": ["autogroup:member"], "dst": ["tag:rgb"], "ip":
["tcp:443"]}` while no other rule matches it.

## Controlling it from elsewhere

Point any OpenRGB SDK client at `SERVER:6742`: another OpenRGB (Settings → SDK Client → add
the server), Home Assistant's OpenRGB integration, or an SDK library such as
`openrgb-python`. From a shell with OpenRGB installed:

```sh
openrgb --client SERVER:6742 --list-devices
```

(That command also runs local detection first, so it can take a while and lists local devices
too.)

## License

This repository's files: MIT, see [LICENSE](LICENSE). The image bundles OpenRGB, which is
GPL-2.0-or-later.
