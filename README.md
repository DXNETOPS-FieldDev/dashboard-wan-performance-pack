# WAN Performance Pack

WAN performance dashboards for DX NetOps: is a site down or slow, which sites lose packets and what is on those links, top device bandwidth, and an SD-WAN router deep dive. Queried live from Performance Center OData4 (Site Health also reads AppNeta).

> **Generated repository.** This repo is built by [netops-dashboard-factory](https://github.com/DXNETOPS-FieldDev/netops-dashboard-factory) from curated dashboards in netops-dashboard-studio. Do not edit it directly — changes are overwritten on the next release. Open an issue instead.

**Version:** 1.0.2 · **Targets:** enterprise, portal · **Technologies:** wan, sdwan, pc-odata4, appneta

## Dashboards

| Dashboard | Screenshot | Description |
|---|---|---|
| [Site Health — Down or Slow?](docs/netops-site-health.md) | [View](docs/Dashboard-Gallery.md#netops-site-health) | Is this site down, or just slow? One page, a Site dropdown over every measured site |
| [Packet Loss — Which Sites, and What's On Those Links](docs/netops-packet-loss.md) | [View](docs/Dashboard-Gallery.md#netops-packet-loss) | Which sites exceed a loss threshold, and what is on those links |
| [Device Summary](docs/netops-topn-bandwidth.md) | [View](docs/Dashboard-Gallery.md#netops-topn-bandwidth) | Device Summary: top-N device bandwidth with a group filter (client screenshot replica) |
| [Device Deep Dive — SD-WAN Routers](docs/netops-device-sdwan.md) | [View](docs/Dashboard-Gallery.md#netops-device-sdwan) | Everything on any device holding SD-WAN tunnels, through a live Device dropdown |

Each dashboard links to its guide in [`docs/`](docs/); the importable JSON is in [`dashboards/`](dashboards/).

## Requirements

- **Grafana** >=12.0.0
- **Plugin:** Infinity (`yesoreyeram-infinity-datasource`) >=3.0.0
- **Datasource `${DS_PC_ODATA4}`** — DX NetOps PC OData4: Infinity datasource for Performance Center OData4, base URL ending at /pc/odata4/api (e.g. <scheme>://<portal-host>/pc/odata4/api). NetOps Portal's built-in 'NetOps OData for Default Tenant' datasource already has this form.
- **Plugin:** Infinity (`yesoreyeram-infinity-datasource`) >=3.0.0
- **Datasource `${DS_APPNETA}`** — AppNeta: Infinity datasource for the AppNeta REST API, base URL ending at /api (e.g. https://<your-appneta-host>/api), sending your AppNeta API token in an Authorization header. Only Site Health uses it.

## Verified with

| Component | NetOps Portal (embedded Grafana) | Enterprise Grafana |
|---|---|---|
| Pack | 1.0.2 | 1.0.2 |
| DX NetOps | 25.4.12 | 25.4.12 |
| Grafana | 12.4.2 | 12.4.12 |
| Infinity plugin (`yesoreyeram-infinity-datasource`) | 3.6.0 | 4.1.1 |
| Infinity plugin (`yesoreyeram-infinity-datasource`) | 3.6.0 | 4.1.1 |

Verified:

- **NetOps Portal (embedded Grafana)** (2026-12-09): install, rendering, data, links between dashboards, drill-down to Performance Center, embedded view and re-install.
- **Enterprise Grafana** (2026-12-09): install with deploy.py, rendering, data, links between dashboards, drill-down to Performance Center and re-install.

## Create the datasource

Do this once per Grafana, before installing. If your Grafana already has a datasource of the right type that reaches the same system, skip it and use that one.

1. Open the Grafana you are installing into: for Enterprise Grafana its own address; for NetOps Portal the embedded Grafana (Performance → Grafana Dashboards).
2. Go to Connections → Data sources → Add new data source.
3. Choose the type named below, enter the settings, then Save & test.
4. The name is yours to choose. The installer picks the only matching datasource, or asks which one.

### DX NetOps PC OData4 (`${DS_PC_ODATA4}`)

Type: **Infinity** (plugin `yesoreyeram-infinity-datasource`; install it from Connections → Add new connection if it is missing).

| Setting | Value |
|---|---|
| URL | `https://<portal-host>/pc/odata4/api` (add `:<port>` if your Portal does not use 443) |
| Authentication | Basic authentication: a NetOps Portal user that can read the data, and its password |
| Allowed hosts | `https://<portal-host>` |
| Health check (optional) | enable the custom health check, URL `/getSchemaVersion()` |

- On the NetOps Portal's own Grafana the built-in **NetOps OData for Default Tenant** datasource already has this form. Use it, and skip this section.
- The URL must end at `/pc/odata4/api`: the dashboards' queries start after it. The installer refuses a datasource whose URL does not.

### AppNeta (`${DS_APPNETA}`) — optional

> **Optional.** Only the Site Health dashboard uses AppNeta (it compares a site's availability with AppNeta's own measurements, so it needs an AppNeta account and an API token). If you do not have AppNeta, skip it: Site Health is not installed and the other three dashboards work without it.
>
> **Enterprise Grafana:** if there is no such datasource, `deploy.py` asks whether you have AppNeta. Answer no and `netops-site-health.json` is skipped while the rest install; answer yes and it asks for the address and API key, tests the key, and creates the datasource for you (needs Grafana Admin rights). For unattended installs use `--skip-optional`, or set `DS_APPNETA_URL` and `DS_APPNETA_API_KEY`.
>
> **NetOps Portal:** the Portal importer does not ask. If you do not have AppNeta, delete `netops-site-health.json` from `dashboards/` and its entry from `deploy/folder-map.json` before importing.

Type: **Infinity** (plugin `yesoreyeram-infinity-datasource`). Only the Site Health dashboard uses this datasource; the other three do not need it.

| Setting | Value |
|---|---|
| URL | `https://<your-appneta-host>/api` |
| Authentication | none (the token goes in a header, below) |
| Custom HTTP header | name `Authorization`, value `Token <your AppNeta API token>` (the word `Token`, a space, then the token; not `Bearer`) |
| Allowed hosts | `https://<your-appneta-host>` |

- Create the token in AppNeta under your user profile → API Access Tokens. A token belongs to one user and sees only the organizations that user can see.
- A 401 means the header value is missing the `Token ` prefix or has a stray space; a 403 means the token's user cannot see the organization you picked.

## Install

Download the latest release zip (or clone this repo), then follow the steps for your target.

**Keep every dashboard's UID unchanged.** Grafana addresses a dashboard by its UID, and every link from one dashboard to another
(drill-downs included) uses that UID; Grafana has no variable for another dashboard's UID, so a changed UID breaks
the links. Both installers below keep the UIDs. If you import by hand, leave the UID field on Grafana's import screen
as it is. Datasources are different: they are chosen per install through the `${DS_*}` inputs.

### Enterprise Grafana

Needs the Infinity plugin, an Infinity datasource for Performance Center whose URL ends at
`/pc/odata4/api`, and a Grafana service-account token (or a user) with Editor or Admin rights.
Python 3.9+, no extra packages.

```sh
python3 deploy/deploy.py
```

It asks for the Grafana address (the host is enough: `https://grafana.example.com`) and a token, or a user and
password if you press Enter at the token. It checks Grafana, the plugin and the datasource, and stops with a plain
message if anything is wrong, before it changes anything. Then it installs. Re-running is safe: folders are reused
and dashboards are updated in place.

When the Grafana has exactly one matching datasource the installer picks it. Options:

- `--dry-run`: show the plan and change nothing. `--check`: check only.
- `--datasource "<name>"`: use this datasource when more than one fits.
- `--skip-optional`: skip an optional datasource that is missing, and the dashboards that need it, without asking.
- `--insecure`: skip TLS verification (a self-signed certificate). Or set `SSL_CERT_FILE` to your CA bundle.

To run it without questions, set `GRAFANA_URL` and `GRAFANA_SERVICE_ACCOUNT_TOKEN` (or `GRAFANA_USER` and
`GRAFANA_PASSWORD`) first. The folder tree comes from `deploy/folder-map.json`.

Manual alternative: Grafana UI → Dashboards → New → Import → upload a file from `dashboards/`. Grafana
prompts for each `${DS_*}` input. Keep the UID shown on that screen unchanged.

### NetOps Portal (Grafana on NODE)

The installer is included in this repository: `deploy/portal/netops-dashboard-util.sh`. It needs `bash`, `curl`
and `python3`, and network access to the Portal. Run everything from the folder you unzipped (or cloned):

```sh
# 1. The Portal connection. Edit the new file: set TARGET_TYPE=netops-grafana, PORTAL_HOST, PORTAL_USER and
#    PORTAL_PASSWORD (and PORTAL_PORT / SSO_PORT if your Portal doesn't use 8182 / 8382).
cp deploy/portal/dashboard-connection.properties.example dashboard-connection.properties

# 2. The datasource map: name the Portal datasource to map to.
cp deploy/datasource-map.example.json datasource-map.json    # edit the value

# 3. Check the connection, then install.
deploy/portal/netops-dashboard-util.sh --batch list
DATASOURCE_MAP_FILE=datasource-map.json deploy/portal/netops-dashboard-util.sh --batch import \
  deploy/folder-map.json dashboards

# 4. When you are done, end the session.
deploy/portal/netops-dashboard-util.sh logout
```

The installer reads `deploy/folder-map.json` + `dashboards/` and remaps `"${DS_PC_ODATA4}"` using your map.
NetOps Portal's built-in "NetOps OData for Default Tenant" datasource is the one to map to. Re-running is safe:
dashboards are updated in place. `dashboard-connection.properties` holds your password; it is git-ignored.
Edit the existing lines of that file (don't add a second copy of a setting), and don't also export the same
`PORTAL_*` variables in your shell: the installer then stops with exit code 1 and prints nothing.
The installer's own manual is `deploy/portal/README.md`.

## Repository layout

```
pack.json                           resolved manifest (dashboards, requirements, source commit)
dashboards/<slug>.json              dashboard JSON with ${DS_*} inputs
deploy/folder-map.json              folder tree (used by deploy.py and the Portal installer)
deploy/datasource-map.example.json  datasource map template
deploy/deploy.py                    Enterprise Grafana installer
deploy/portal/                      NetOps Portal installer (netops-dashboard-util.sh), config example and manual
docs/<slug>.md                      per-dashboard guide
docs/Dashboard-Gallery.md           screenshots and descriptions
docs/screenshots/<slug>.png         dashboard screenshots
```

## License

See [LICENSE](LICENSE). `deploy/portal/` contains the NetOps Portal dashboard importer (`netops-dashboard-util`), included unmodified with its author's permission; it is not covered by the MIT License.

## Support

Open an issue on this repository.
