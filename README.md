# OpenRGB GUI for Unraid

[OpenRGB](https://openrgb.org/) 1.x in a container: the OpenRGB GUI in your browser (noVNC),
an optional VNC port, and an always-on OpenRGB SDK server so other OpenRGB instances, Home
Assistant, scripts and SDK clients can reach it.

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

## Ports and settings

| Port | Purpose |
| :--- | :--- |
| 5800 | Web GUI (noVNC): `http://SERVER:5800/` |
| 5900 | VNC (optional) |
| 6742 | OpenRGB SDK server |

| Variable | Default | Meaning |
| :--- | :--- | :--- |
| `OPENRGB_SERVER_PORT` | `6742` | SDK server port inside the container (map the same container port) |
| `OPENRGB_SERVER_HOST` | `0.0.0.0` | SDK server bind address |
| `PLUGIN_URLS` | *(empty)* | Pipe-delimited `.so`/`.deb` URLs, downloaded once. Empty: the official Effects plugin for the image's OpenRGB version. `none`: no downloads. |
| `OPENRGB_INITIAL_PROFILE` | | Profile to load at start |
| `OPENRGB_LOGLEVEL` | `verbose` | OpenRGB log level shown in the container log (`verbose` lists each plugin load) |
| `OPENRGB_EXTRA_ARGS` | | Extra `openrgb` arguments |
| `OPENRGB_NOAUTOCONNECT` | `1` | Pass `--noautoconnect` (don't connect to other local OpenRGB servers) |
| `OPENRGB_HIDE_I2C_WARNING` | `1` | Pre-dismiss the I2C warning dialog |
| `OPENRGB_SKIP_ZONE_CHECKS` | `1` | Skip the modal "unconfigured zones" dialog after detection |
| `VNC_PASSWORD` | | Password for the web GUI and VNC |
| `WEB_LISTENING_PORT` / `VNC_LISTENING_PORT` | `5800` / `5900` | GUI ports inside the container |
| `USER_ID` / `GROUP_ID` / `SUP_GROUP_IDS` | `99` / `100` / | User, group and extra groups OpenRGB runs as |

Every other [jlesage/baseimage-gui](https://github.com/jlesage/docker-baseimage-gui) variable
(`DISPLAY_WIDTH`, `DARK_MODE`, …) works too.

`/config` holds everything: settings and profiles in `/config/xdg/config/OpenRGB/`, plugins in
`/config/xdg/config/OpenRGB/plugins/`, and the drop-in folder `/config/plugins/`.

## Plugins

Two ways, both checked on every start:

1. **`PLUGIN_URLS`**: `https://…/A.so|https://…/B_Trixie_amd64.deb`. A `.deb`'s plugin `.so` is
   extracted. A file already present is not downloaded again; delete it from the plugin folder
   to update.
2. **Drop-in folder**: copy `.so` files to `/config/plugins/` (Unraid:
   `/mnt/user/appdata/openrgb/plugins/`). Newer files replace the installed copy.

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

  then pass each bus: `--device /dev/i2c-0 --device /dev/i2c-1 …` (`ls /dev/i2c-*`).
- **USB / HID controllers**: `--device /dev/bus/usb` and `--device /dev/hidraw0 …`
  (`ls /dev/hidraw*`).
- These nodes are usually `root:root 0600`. Either run as `USER_ID=0`/`GROUP_ID=0`, or give the
  nodes a group (udev rule on the host) and add it via `SUP_GROUP_IDS`. `--privileged` is a last
  resort, not a requirement.

See OpenRGB's [SMBus notes](https://openrgb.org/) and [supported devices](https://openrgb.org/devices.html).

## Choosing the OpenRGB version

`OPENRGB_VERSION` (build arg) is resolved by [`scripts/resolve-openrgb.sh`](scripts/resolve-openrgb.sh),
shared with [Bluscream/unraid-openrgb](https://github.com/Bluscream/unraid-openrgb):

| Selector | Resolves to | Installed from |
| :--- | :--- | :--- |
| `latest` (default) | newest stable `release_*` tag on Codeberg | official trixie `.deb` |
| `beta` | newest release incl. `release_candidate_*` (equals `latest` when none is newer) | official trixie `.deb` |
| `alpha` | newest `master` commit with a GitLab CI build (Codeberg `master` head if GitLab is unreachable) | built from source at that commit |
| `release_1.1`, `1.1`, `1.0rc2` | that release | official trixie `.deb` |
| commit hash (7–40 hex) | the release built from it, else that commit | `.deb` or source build |

`OPENRGB_BUILD=auto|deb|source` forces the method. Upstream marks candidates only by tag name.
GitLab rate-limits anonymous API calls; pass a `read_api` token as `GITLAB_TOKEN` (build secret
`gitlab_token`) if `alpha`/commit lookups fail.

The image records what it got: labels `org.openrgb.version`, `org.openrgb.tag`,
`org.openrgb.commit`, `org.openrgb.requested`, and `/usr/share/openrgb-container/build.env`
inside the image.

## Build

```sh
./build.sh                       # latest -> openrgb-gui-unraid:1.1
./build.sh beta -t openrgb-gui-unraid:beta
OPENRGB_VERSION=alpha GITLAB_TOKEN=… ./build.sh
```

`build.sh` resolves the selector on the host, pins the build to the exact tag/commit and fills
the labels. If your `docker` CLI talks to another machine, set `BUILD_CONTEXT` to the checkout
path as that machine sees it. A plain `docker build -f Dockerfile.gui --build-arg
OPENRGB_VERSION=… .` works too, without the version labels.

The GitHub workflow (`.github/workflows/build-docker.yml`) runs only on manual dispatch, with an
`openrgb_version` input and an optional push to GHCR.

## Unraid template

[`Bluscream/Unraid-Templates` → `openrgb-gui-unraid.xml`](https://github.com/Bluscream/Unraid-Templates):
unprivileged, appdata `/mnt/user/appdata/openrgb`, WebUI on port 5800, SDK on 6742.

### Tailscale (Unraid's built-in hook)

The template ships the Tailscale fields **disabled**, preset for hostname `rgb`, HTTPS Serve of
the noVNC port 5800 and state in `/config/.tailscale_state`. Before enabling:

1. Delete any stale `rgb` machine in the Tailscale admin console (or the node becomes `rgb-1`).
2. Keep the `ORG_CMD=/init` variable: the hook replaces the entrypoint and starts `ORG_CMD`;
   without it the container exits with a working tunnel and no OpenRGB.
3. Enable "Use Tailscale", start, and open the login URL printed in the container log once.
   OpenRGB starts only after that login.

The hook runs tailscaled with userspace networking and serves only one HTTP port, so the
image adds a raw TCP forward for the SDK (`tailscale serve --tcp 6742`, from
`/etc/cont-init.d/60-tailscale-sdk.sh`; `TAILSCALE_SDK_SERVE=0` disables it). Result:
`https://rgb.<tailnet>.ts.net/` (GUI) and `rgb.<tailnet>.ts.net:6742` (SDK).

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

GPL-2.0, like OpenRGB. See [LICENSE](LICENSE).
