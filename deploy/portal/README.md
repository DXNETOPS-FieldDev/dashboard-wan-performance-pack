# netops-dashboard-util.sh

A single bash script for migrating and managing Grafana dashboards across **NetOps
Portal's embedded Grafana** and **Standalone Enterprise Grafana** instances — pull
dashboards from GitHub, a live Grafana instance, Grafana.com's public library, or
local files, and land them in either kind of target, with interactive or scripted
datasource remapping along the way.

This document assumes nothing about your setup — it walks through installation,
every configuration option (as both an environment variable and a properties-file
entry), every command, and includes real sample output for each.

## Table of contents

- [What this tool does](#what-this-tool-does)
- [Prerequisites](#prerequisites)
- [Getting the script](#getting-the-script)
- [Configuration](#configuration)
  - [How configuration is read (precedence)](#how-configuration-is-read-precedence)
  - [Required: choosing a target](#required-choosing-a-target)
  - [Target A: NetOps Portal embedded Grafana](#target-a-netops-portal-embedded-grafana)
  - [Target B: Standalone Enterprise Grafana](#target-b-standalone-enterprise-grafana)
  - [Source: a live Grafana instance](#source-a-live-grafana-instance)
  - [GitHub authentication](#github-authentication)
  - [Batch-mode datasource mapping](#batch-mode-datasource-mapping)
- [Quick start](#quick-start)
- [Commands reference](#commands-reference)
  - [`list`](#list)
  - [`find`](#find)
  - [`import`](#import)
  - [`datasources`](#datasources)
  - [`export`](#export)
  - [`move`](#move)
  - [`delete`](#delete)
  - [`logout`](#logout)
- [The datasource-mapping workflow](#the-datasource-mapping-workflow)
- [Batch mode (`--batch`)](#batch-mode---batch)
- [Debug mode (`--debug`)](#debug-mode---debug)
- [Folder hierarchy manifest format](#folder-hierarchy-manifest-format)
- [Troubleshooting](#troubleshooting)
- [Known limitations](#known-limitations)
- [Files in this repository](#files-in-this-repository)

## What this tool does

It moves Grafana dashboards (and, where needed, rewrites which datasource they
point at) between any combination of:

**Sources:**
- A GitHub repository (public or private) containing dashboard JSON files
- A live Grafana instance (NetOps Portal embedded, or standalone) reachable over
  its own HTTP(S) API
- A single local dashboard JSON file
- A local directory of dashboard JSON files
- A local folder-hierarchy manifest + directory (see
  [Folder hierarchy manifest format](#folder-hierarchy-manifest-format))
- Grafana.com's public dashboard library, by numeric ID
- A generic tarball/zip URL (non-GitHub host)

**Targets:**
- NetOps Portal's embedded Grafana (authenticated via Portal's SSO login flow)
- A Standalone Enterprise Grafana instance (authenticated via a service account
  token or basic auth)

Five supported end-to-end scenarios fall out of that combination:

| # | Source | Target |
|---|--------|--------|
| a | GitHub | NetOps Portal Embedded Grafana |
| b | GitHub | Standalone Enterprise Grafana |
| c | Standalone Enterprise Grafana | NetOps Portal Embedded Grafana |
| d | Standalone Enterprise Grafana | Standalone Enterprise Grafana |
| e | NetOps Portal Embedded Grafana | NetOps Portal Embedded Grafana |

Scenario e (Portal-to-Portal) needs no special command — point `import` at a
source URL that contains `/pc/grafana` (e.g.
`https://source-portal.example.com:8182/pc/grafana`) and it's detected
automatically. See [Source: a live Grafana instance](#source-a-live-grafana-instance)
for the credentials it needs.

Along the way, the tool detects which datasources the incoming dashboards
reference and lets you remap them to real datasources that exist on your target
— either by answering a prompt per datasource, or by supplying a mapping file
up front and running unattended (see [Batch mode](#batch-mode---batch)).

## Prerequisites

- **bash** (the script is a single bash script; no other shell is supported)
- **python3** (used internally for all JSON handling — no external Python
  packages required, only the standard library)
- **curl**
- Network access from wherever you run this to:
  - your target Grafana/Portal instance
  - your source, if it's a live Grafana instance
  - `github.com` (or your GitHub Enterprise host), if importing from GitHub
  - `grafana.com`, if importing by numeric ID from the public library

Nothing needs to be installed on the Grafana/Portal side — this tool only talks
to the standard Grafana HTTP API (and, for NetOps Portal, Portal's SSO login
endpoint).

## Getting the script

Clone this repository (or copy the files) to a machine that has the network
access described above, then make the script executable:

```bash
git clone <this-repository-url>
cd pc-dashboards-cli
chmod +x netops-dashboard-util.sh
```

Running it with no arguments prints full built-in usage:

```
$ ./netops-dashboard-util.sh
netops-dashboard-util.sh — Manage and migrate Grafana dashboards across NetOps Portal
embedded Grafana and Standalone Enterprise Grafana instances.

Explicit Target Selection:
  Set TARGET_TYPE in dashboard-connection.properties or environment:
    - TARGET_TYPE=netops-grafana     : Target NetOps Portal embedded Grafana
    - TARGET_TYPE=standalone-grafana : Target Standalone Enterprise Grafana instance

Supported Import Scenarios:
  a. GitHub -> NetOps Portal Embedded Grafana
  b. GitHub -> Standalone Enterprise Grafana
  c. Standalone Enterprise Grafana -> NetOps Portal Embedded Grafana
  d. Standalone Enterprise Grafana -> Standalone Enterprise Grafana
  e. NetOps Portal Embedded Grafana -> NetOps Portal Embedded Grafana

Portal-to-Portal import (scenario e):
  Pass a source URL that contains /pc/grafana (e.g.
  https://source-portal.example.com:8182/pc/grafana) and it's detected
  automatically -- no different command syntax than any other live-source
  import. Requires SOURCE_PORTAL_PASSWORD (and optionally SOURCE_PORTAL_USER,
  default 'admin') to be set, since Portal's own gateway only accepts a
  session obtained via its SSO login, not a token/basic-auth header. See
  SECTION C2 in dashboard-connection.properties.example.

Commands:
  list [target-folder | source-url | github-url | local-dir]
  find <keyword>
  import <source> [folder-or-dir]
  datasources [grafana-url]
  export <dashboard-uid> <out-file.json>
  move <dashboard-uid> <target-folder>
  delete <uid-or-title>
  logout
  ...
```

(Exit code is 1 when no command is given — this is treated as a help request,
not an error.)

## Configuration

Every setting the tool needs — which target to use, its host/credentials, the
source's credentials if applicable, GitHub token, etc. — can be supplied
**either as a shell environment variable, or as a line in a properties file**.
Both forms use the exact same name (e.g. `PORTAL_HOST` is `PORTAL_HOST` in both
places), so you can mix and match freely.

### How configuration is read (precedence)

1. On startup, the script looks for a properties file (default:
   `./dashboard-connection.properties`, i.e. in the directory you run the
   script from). Every `KEY=value` line in that file is loaded as if you had
   exported it — **but only if that variable isn't already set in your shell
   environment.**
2. A real environment variable you've already exported always wins over the
   file. This means you can keep a properties file configured for your normal
   day-to-day target, and override just one setting for a single command by
   exporting it first — no editing required.
3. To use a properties file at a different path, set `DASHBOARD_PROPERTIES_FILE`
   before running the script:
   ```bash
   export DASHBOARD_PROPERTIES_FILE=/path/to/my.properties
   ./netops-dashboard-util.sh list
   ```

To start using a properties file, copy the template and fill it in:

```bash
cp dashboard-connection.properties.example dashboard-connection.properties
```

**Security note:** once filled in, `dashboard-connection.properties` contains
real credentials. It should never be committed to version control (this repo's
`.gitignore` should exclude it — double check before your first commit) and
should not be left world-readable.

If you'd rather never create that file and drive everything from the command
line/CI environment instead, every example below shows the equivalent
`export` form — the tool works identically either way.

### Required: choosing a target

Every command needs to know what kind of Grafana it's talking to. This is the
one setting you cannot skip.

| | Env var | Properties file line |
|---|---|---|
| Target NetOps Portal's embedded Grafana | `export TARGET_TYPE=netops-grafana` | `TARGET_TYPE=netops-grafana` |
| Target a Standalone Enterprise Grafana | `export TARGET_TYPE=standalone-grafana` | `TARGET_TYPE=standalone-grafana` |

If `TARGET_TYPE` isn't set anywhere, every command fails immediately with a
clear message rather than guessing:

```
$ env -u TARGET_TYPE ./netops-dashboard-util.sh list
Error: TARGET_TYPE is not set in dashboard-connection.properties or environment. Set TARGET_TYPE=netops-grafana or TARGET_TYPE=standalone-grafana.
```

### Target A: NetOps Portal embedded Grafana

Active when `TARGET_TYPE=netops-grafana`. The tool authenticates the same way
your browser does — by logging into Portal's SSO endpoint — then talks to
Grafana through Portal's `/pc/grafana` gateway.

| Setting | Required? | Env var | Properties file |
|---|---|---|---|
| Portal hostname | Yes | `export PORTAL_HOST=portal.example.com` | `PORTAL_HOST=portal.example.com` |
| Portal admin/SSO username | No (defaults to `admin`) | `export PORTAL_USER=admin` | `PORTAL_USER=admin` |
| Portal admin/SSO password | Yes | `export PORTAL_PASSWORD=...` | `PORTAL_PASSWORD=...` |
| Scheme (http/https) | No (defaults to `https`) | `export PORTAL_SCHEME=https` | `PORTAL_SCHEME=https` |
| Portal API port | No (defaults to 8182 for https, 8181 for http) | `export PORTAL_PORT=8182` | `PORTAL_PORT=8182` |
| Portal SSO port | No (defaults to 8382 for https, 8381 for http) | `export SSO_PORT=8382` | `SSO_PORT=8382` |

Minimal example (env-var only, no properties file):

```bash
export TARGET_TYPE=netops-grafana
export PORTAL_HOST=portal.example.com
export PORTAL_USER=admin
export PORTAL_PASSWORD='your-password'
./netops-dashboard-util.sh list
```

Equivalent `dashboard-connection.properties`:

```properties
TARGET_TYPE=netops-grafana
PORTAL_HOST=portal.example.com
PORTAL_USER=admin
PORTAL_PASSWORD=your-password
```

On first use of any command, you'll see the login happen automatically:

```
Connecting to NetOps Portal at portal.example.com...
Authenticating against NetOps Portal SSO (https://portal.example.com:8382)...
Logged in to NetOps Portal as admin @ portal.example.com
```

The resulting session is cached in `~/.netops-dashboards-session-cookies` so
subsequent commands in the same session don't need to log in again — until it
expires, at which point the tool automatically re-authenticates. Run
[`logout`](#logout) to clear it manually.

### Target B: Standalone Enterprise Grafana

Active when `TARGET_TYPE=standalone-grafana`. This talks directly to a plain
Grafana instance's own API — no Portal/SSO involved.

| Setting | Required? | Env var | Properties file |
|---|---|---|---|
| Grafana base URL | Yes | `export TARGET_GRAFANA_URL=https://grafana.example.com:3000` | `TARGET_GRAFANA_URL=https://grafana.example.com:3000` |
| Service account token (recommended) | One of token/user+password | `export TARGET_GRAFANA_TOKEN=glsa_...` | `TARGET_GRAFANA_TOKEN=glsa_...` |
| Basic-auth username | One of token/user+password | `export TARGET_GRAFANA_USER=admin` | `TARGET_GRAFANA_USER=admin` |
| Basic-auth password | One of token/user+password | `export TARGET_GRAFANA_PASSWORD=...` | `TARGET_GRAFANA_PASSWORD=...` |

If neither a token nor a user/password is set, requests are sent unauthenticated
(only useful if your Grafana instance has anonymous access enabled).

Example:

```bash
export TARGET_TYPE=standalone-grafana
export TARGET_GRAFANA_URL=http://localhost:3000
export TARGET_GRAFANA_USER=admin
export TARGET_GRAFANA_PASSWORD='your-password'
./netops-dashboard-util.sh list
```

If `TARGET_GRAFANA_URL` is missing, you get a clear error rather than a
confusing connection failure:

```
$ TARGET_TYPE=standalone-grafana ./netops-dashboard-util.sh list
Error: TARGET_TYPE=standalone-grafana requires TARGET_GRAFANA_URL to be set in dashboard-connection.properties.
```

### Source: a live Grafana instance

Needed only when importing from a live Grafana instance (`import
<grafana-url> ...`) or listing/inspecting one (`list <grafana-url>`,
`datasources <grafana-url>`). This is independent of, and can be a completely
different kind of instance from, your target. Which credentials you need
depends entirely on the **shape of the URL** — detected automatically, no
flag needed:

- A URL that does **not** contain `/pc/grafana` is treated as a standalone
  Grafana instance.
- A URL that **does** contain `/pc/grafana` is treated as a NetOps Portal
  instance, and uses Portal's own SSO login instead (scenario e,
  Portal-to-Portal).

**Standalone Grafana source** (URL does not contain `/pc/grafana`):

| Setting | Env var | Properties file |
|---|---|---|
| Service account token (recommended) | `export SOURCE_GRAFANA_TOKEN=glsa_...` | `SOURCE_GRAFANA_TOKEN=glsa_...` |
| Basic-auth username | `export SOURCE_GRAFANA_USER=admin` | `SOURCE_GRAFANA_USER=admin` |
| Basic-auth password | `export SOURCE_GRAFANA_PASSWORD=...` | `SOURCE_GRAFANA_PASSWORD=...` |

```bash
export SOURCE_GRAFANA_USER=admin
export SOURCE_GRAFANA_PASSWORD='your-password'
./netops-dashboard-util.sh import http://source-grafana.example.com:3000 "My Folder"
```

**NetOps Portal source** (URL contains `/pc/grafana` — Portal-to-Portal,
scenario e): Portal's own gateway ignores `Authorization` headers entirely
and only accepts a session obtained via its SSO login — confirmed
empirically, not a guess — so `SOURCE_GRAFANA_*` above does not apply here.
Use these instead:

| Setting | Required? | Env var | Properties file |
|---|---|---|---|
| Source Portal admin/SSO username | No (defaults to `admin`) | `export SOURCE_PORTAL_USER=admin` | `SOURCE_PORTAL_USER=admin` |
| Source Portal admin/SSO password | Yes | `export SOURCE_PORTAL_PASSWORD=...` | `SOURCE_PORTAL_PASSWORD=...` |
| SSO scheme override | No (defaults to the source URL's own scheme) | `export SOURCE_SSO_SCHEME=https` | `SOURCE_SSO_SCHEME=https` |
| SSO port override | No (defaults to 8382 for https / 8381 for http) | `export SOURCE_SSO_PORT=8382` | `SOURCE_SSO_PORT=8382` |

```bash
export SOURCE_PORTAL_USER=admin
export SOURCE_PORTAL_PASSWORD='your-source-portal-password'
./netops-dashboard-util.sh import https://source-portal.example.com:8182/pc/grafana "My Folder"
```

The source session is cached separately from the target's
(`~/.netops-dashboards-source-session-cookies`), so importing Portal-to-Portal
— even using the same instance as both source and target — never mixes up
the two logins.

### GitHub authentication

Only needed for private repositories — public repos work with no
configuration at all.

| Setting | Env var | Properties file |
|---|---|---|
| GitHub personal access token | `export GITHUB_TOKEN=ghp_...` | `GITHUB_TOKEN=ghp_...` |

```bash
export GITHUB_TOKEN=ghp_your_token_here
./netops-dashboard-util.sh import https://github.com/your-org/private-dashboards-repo
```

Without a token, importing from a private repo fails with a clear
authentication error rather than a silent empty import.

### Batch-mode datasource mapping

Only needed if you use the [`--batch`](#batch-mode---batch) flag.

| Setting | Env var | Properties file |
|---|---|---|
| Path to the datasource mapping JSON file | `export DATASOURCE_MAP_FILE=./datasource-map.json` | `DATASOURCE_MAP_FILE=./datasource-map.json` |

See [Batch mode](#batch-mode---batch) below for the file format.

## Quick start

The fastest way to see the tool work end to end, using only environment
variables (no properties file):

```bash
export TARGET_TYPE=netops-grafana
export PORTAL_HOST=portal.example.com
export PORTAL_USER=admin
export PORTAL_PASSWORD='your-password'

./netops-dashboard-util.sh import https://github.com/your-org/your-dashboards-repo
```

If that repository has a `deploy/folder-map.json` manifest, this recreates its
whole folder tree on your target. If not, every `.json` file found gets
imported flat into one folder named after the repository.

## Commands reference

All commands are invoked as `./netops-dashboard-util.sh <command> [args...]`.
Two flags can be added anywhere in the argument list: `--batch` (see
[below](#batch-mode---batch)) and `--debug` (see [below](#debug-mode---debug)).

### `list`

```
list [target-folder | source-url | github-url | local-dir]
```

Behavior depends on the argument:

- **No argument** — lists every folder on your configured *target*:
  ```
  $ ./netops-dashboard-util.sh list
  Fetching folders from target Grafana...
  UID             TARGET FOLDER PATH
  --------------  ------------------
  efx9oeit4u2gwb  Alarms
  cfxv9ugqqtr0gb  Operational Reports / Alarm Reports
  ```
- **A target folder name or UID** — lists the dashboards inside it:
  ```
  $ ./netops-dashboard-util.sh list "Alarm Reports"
  Fetching folders from target Grafana...
  UID                    FOLDER         TITLE
  ---------------------  -------------  -------------------------------
  spectrum-alarm-log     Alarm Reports  Alarm Log
  ```
- **A live Grafana URL** (`http://`/`https://`, not GitHub) — lists that
  *source's* folders (requires `SOURCE_GRAFANA_*` credentials if not
  anonymous):
  ```
  $ ./netops-dashboard-util.sh list http://source-grafana.example.com:3000
  UID             SOURCE FOLDER PATH
  --------------  ------------------
  efz9thssiob28c  QA Root
  bfz9thsvak8w0c  QA Root / QA Detail
  ```
- **A GitHub repository URL** — previews what importing it would do, without
  changing anything:
  ```
  $ ./netops-dashboard-util.sh list https://github.com/your-org/your-dashboards-repo
  Downloading GitHub repository archive...
  Root Folder: Operational Reports
    - Alarm Reports (7 dashboards)
    - Asset Reports (7 dashboards)
  ```
- **A local directory** — lists the `.json` files in it.

Note that `list` only ever looks at *one* folder at a time (or the top-level
folder tree). To find a specific dashboard by name across every folder on
the target, use [`find`](#find) instead.

### `find`

```
find <keyword>
```

Searches dashboard **titles** across every folder on the target (using
Grafana's own search) and prints uid + folder + title — the quick way to
find a specific dashboard's uid for `export`/`move`/`delete`, without
listing folders one at a time:

```
$ ./netops-dashboard-util.sh find "Alarm"
Searching target dashboards for 'Alarm'...
UID                         FOLDER         TITLE
--------------------------  -------------  ----------------------------------------
spectrum-alarm-activity     Alarm Reports  Alarm Activity by User
spectrum-alarm-log          Alarm Reports  Alarm Log
spectrum-top-alarms         Alarm Reports  Top-N Most Common Alarms
```

If nothing matches, it says so explicitly rather than printing nothing:
```
$ ./netops-dashboard-util.sh find "NoSuchThing"
Searching target dashboards for 'NoSuchThing'...
(none found)
```

### `import`

```
import <source> [folder-or-dir]
```

`<source>` is inspected to decide which of the following it is:

**1. A live Grafana instance URL** (source) — this covers both a standalone
Grafana source and a NetOps Portal source (scenario e, Portal-to-Portal);
which credentials are needed is detected automatically from the URL shape,
see [Source: a live Grafana instance](#source-a-live-grafana-instance):
```
import <live-grafana-url> [source-folder-title-or-uid|dashboard-title-or-uid|all]
```
Pulls the dashboards in the named source folder **and any of its
subfolders** (each dashboard's own folder structure is mirrored onto the
target). If the name/uid you pass doesn't match any folder, it's tried
against a single dashboard's title/uid instead — so you can pull just one
dashboard without importing its whole containing folder:
```
$ ./netops-dashboard-util.sh import http://source-grafana.example.com:3000 "Spectrum Alarm Analytics"
Fetching dashboard catalog from source instance (http://source-grafana.example.com:3000)...
Source reports 112 total dashboard(s); 1 match.
```
If neither a folder nor a dashboard matches, the error names both possibilities:
```
Error: 'Totally Made Up Name' isn't a known folder title/uid or dashboard title/uid on http://source-grafana.example.com:3000.
```

If you omit the folder entirely:
- In an interactive terminal, you're shown a table of the source's folders
  and asked to pick one (or type `all`):
  ```
  No source folder specified. Folders available on http://source-grafana.example.com:3000:
  #  UID             SOURCE FOLDER PATH
  1  efz9thssiob28c  QA Root
  2  bfz9thsvak8w0c  QA Root / QA Detail

  Pick a folder by number, UID, or title -- 'all' for every dashboard, or 'abort' to cancel: 1
  ```
- In a non-interactive shell (e.g. a script or CI job with no terminal
  attached), the command fails immediately with a clear error instead of
  silently importing everything:
  ```
  $ ./netops-dashboard-util.sh import http://source-grafana.example.com:3000 < /dev/null
  Error: usage: import <source-grafana-url> <source-folder-title-or-uid|all> -- no folder was given and this isn't an interactive terminal, so nothing is assumed. Pass a folder (or the literal 'all') explicitly.
  ```

A filter that matches nothing also fails clearly, showing what *is* available,
rather than silently completing with 0 dashboards:
```
$ ./netops-dashboard-util.sh import http://source-grafana.example.com:3000 "Does Not Exist"
No dashboards matched 'Does Not Exist'. Folders available on http://source-grafana.example.com:3000:
UID             SOURCE FOLDER PATH
--------------  ------------------
efz9thssiob28c  QA Root
Error: Nothing to import -- check the folder name/uid and try again, or pass 'all'.
```

Full example run (folder found, datasources detected and mapped
interactively, import completes):

```
$ export SOURCE_GRAFANA_USER=admin
$ export SOURCE_GRAFANA_PASSWORD='your-password'
$ ./netops-dashboard-util.sh import http://source-grafana.example.com:3000 "QA Root"
Fetching dashboard catalog from source instance (http://source-grafana.example.com:3000)...
Source reports 3 total dashboard(s); 3 match.
Downloading 3 matched dashboard(s)...
Prepared 3 dashboard file(s) for import.
[1/3] Inspecting incoming dashboard batch for datasources...

Detected 1 distinct source datasource reference(s) across incoming dashboard batch:
SOURCE DATASOURCE               EXPECTED PLUGIN TYPE  CONNECTION                    USED BY (dashboards)
-------------------------------  --------------------  ----------------------------  --------------------
Src-Prometheus (uid abc123)     prometheus            http://prometheus:9090        QA Overview

[2/3] Fetching configured datasources from target Grafana...
Configured Datasources available on Target Grafana:
#  UID       NAME          TYPE        CONNECTION
1  xyz789    my-prometheus prometheus  http://prometheus.internal:9090

[3/3] Resolving interactive datasource mapping...
Map the 'prometheus' datasource (used by QA Overview) to target [# or UID, press Enter to leave this one unmapped/as-authored, or 'abort' to cancel the whole import]: 1
  -> Mapped to target DS 'my-prometheus' (UID: xyz789)
  QA Overview [QA Root]                              success
1/1 imported successfully from http://source-grafana.example.com:3000
```

Portal-to-Portal (scenario e) looks identical, just with a `/pc/grafana`
source URL and `SOURCE_PORTAL_*` credentials instead:
```
$ export SOURCE_PORTAL_USER=admin
$ export SOURCE_PORTAL_PASSWORD='your-source-portal-password'
$ ./netops-dashboard-util.sh import https://source-portal.example.com:8182/pc/grafana "My Folder"
Fetching dashboard catalog from source instance (https://source-portal.example.com:8182/pc/grafana)...
Authenticating against source NetOps Portal SSO (https://source-portal.example.com:8382)...
Logged in to source NetOps Portal as admin
Source reports 1 total dashboard(s); 1 match.
Downloading 1 matched dashboard(s)...
Prepared 1 dashboard file(s) for import.
Connecting to NetOps Portal at portal.example.com...
Authenticating against NetOps Portal SSO (https://portal.example.com:8382)...
Logged in to NetOps Portal as admin @ portal.example.com
[1/3] Inspecting incoming dashboard batch for datasources...
...
  Health Monitoring - Pods [My Folder]               success
1/1 imported successfully from https://source-portal.example.com:8182/pc/grafana
```
Note the two separate logins — one against the source Portal, one against
the target Portal (even if, as in a smoke test, they happen to be the same
instance acting as both).

**2. A GitHub repository URL** (or a generic tarball/zip URL from any other
host):
```
import <github-or-tarball-url> [target-folder-name]
```
Downloaded read-only — nothing is ever written back to GitHub. If the
repository has `deploy/folder-map.json`, the whole declared folder tree is
recreated (see [Folder hierarchy manifest format](#folder-hierarchy-manifest-format)).
Otherwise, every `.json` file found is imported flat into one folder (named
after the repo, or your override):
```
$ ./netops-dashboard-util.sh import https://github.com/your-org/your-dashboards-repo
Downloading repository archive...
Root Folder 'Operational Reports' -> afxv9udvj0sn4d
  spectrum-home.json                                 success
  Subfolder 'Alarm Reports' -> cfxv9ugqqtr0gb
  spectrum-alarm-activity.json                       success
25/25 imported successfully under 'Operational Reports'
```

**3. A local hierarchy manifest + directory**:
```
import <manifest.json> <dashboards-dir>
```
Same manifest format as `deploy/folder-map.json` in a GitHub repo, but read
from your own filesystem.

**4. A local directory of `.json` files** (flat import into one folder):
```
import <directory> <target-folder>
```
```
$ ./netops-dashboard-util.sh import ./my-dashboards "My Folder"
```

**5. A single local dashboard JSON file:**
```
import <file.json> <target-folder>
```

**6. A Grafana.com public library dashboard, by its numeric ID:**
```
import <grafana-com-id> <target-folder>
```
```
$ ./netops-dashboard-util.sh import 1860 "Node Exporter"
Downloading dashboard 1860 from Grafana.com...
  grafana.com/1860 (rev 37)                          success
```

### `datasources`

```
datasources [grafana-url]
```

Lists configured datasources, with connection details (URL/host/database) so
you can tell apart two datasources of the same type:

```
$ ./netops-dashboard-util.sh datasources
Fetching datasources from target Grafana...
TYPE        UID       NAME            CONNECTION
----------  --------  --------------  ----------------------------------------
mysql       abc123    prod-mysql      mysql.prod.internal:3306 db=netops
prometheus  def456    prod-prometheus http://prometheus.prod.internal:9090
```

Pass a live Grafana URL to inspect a *source* instance's datasources instead
of your target's:

```bash
./netops-dashboard-util.sh datasources http://source-grafana.example.com:3000
```

### `export`

```
export <dashboard-uid> <out-file.json>
```

Saves a dashboard's current JSON from the target to a local file:

```
$ ./netops-dashboard-util.sh export spectrum-alarm-activity ./alarm-activity.json
Exporting dashboard spectrum-alarm-activity...
Saved to ./alarm-activity.json
```

### `move`

```
move <dashboard-uid> <target-folder>
```

Moves an existing target dashboard into a different folder (creating the
folder if it doesn't exist).

### `delete`

```
delete <uid-or-title>
```

Works on both dashboards and folders, and always asks for confirmation before
doing anything (folder deletion is recursive — everything inside it goes too):

```
$ ./netops-dashboard-util.sh delete "QA Root"
Resolving target folder or dashboard 'QA Root'...
Recursively delete folder 'QA Root' (efz9thssiob28c) and all dashboards in it? [yes/N] yes
Deleting target folder efz9thssiob28c...
Successfully deleted folder efz9thssiob28c
```

### `logout`

```
logout
```

Clears the cached NetOps Portal SSO session (`~/.netops-dashboards-session-cookies`),
forcing a fresh login on the next command:
```
$ ./netops-dashboard-util.sh logout
Removed /home/you/.netops-dashboards-session-cookies
```
If there's nothing cached (e.g. `TARGET_TYPE=standalone-grafana`, where every
request is authenticated independently and there's no session to speak of),
it says so rather than claiming to have removed something:
```
$ ./netops-dashboard-util.sh logout
No cached session found (nothing to do).
```
This only clears the *target's* session. A cached *source* Portal session
(scenario e) is separate and isn't affected — it expires on its own and
re-authenticates automatically on the next command that needs it.

## The datasource-mapping workflow

Whenever an import batch contains dashboards that reference a datasource
(other than Grafana's built-in `-- Grafana --`/`-- Mixed --`/`-- Dashboard --`
pseudo-datasources), the tool walks you through remapping them **before**
writing anything:

1. **Detects** every distinct datasource reference across the whole batch —
   including multiple different datasources used by panels *within the same
   dashboard*.
2. If any dashboard in the batch **already exists on the target**, warns you
   up front that importing will overwrite it, including its current
   datasource wiring:
   ```
   Note: 2 of 3 dashboard(s) in this batch already exist on the target and will be OVERWRITTEN (folder placement, panels, and datasource wiring all get replaced with what's in this batch).
   If you leave a datasource unmapped below, any mapping currently set on an existing target dashboard for that datasource will be reset to the source's raw/unmapped reference.
   ```
3. Shows the target's configured datasources.
4. For each detected source datasource, prompts:
   ```
   Map the 'prometheus' datasource (used by QA Overview) to target [# or UID, press Enter to leave this one unmapped/as-authored, or 'abort' to cancel the whole import]:
   ```
   - Enter a **number or UID** from the target list shown above to map it.
   - Press **Enter** to leave that one unmapped (the dashboard imports with
     its original, as-authored datasource reference).
   - Type **`abort`** (or `quit`/`q`/`cancel`) to cancel the *entire* import —
     nothing gets written.
   - An invalid entry re-prompts with a clear message instead of silently
     treating it as "skip."
5. If the target has **no** datasources configured at all, you're asked once
   whether to proceed with everything unmapped, rather than the import
   silently going ahead:
   ```
   Warning: No configured datasources found on target Grafana instance.
   Dashboards will import with their original datasource references untouched, and will
   likely show 'datasource not found' until you create a matching datasource and remap
   manually. Proceed? [y/N]
   ```

In a non-interactive shell (no terminal attached), all of the above prompts
are skipped and the import proceeds automatically with everything left
as-authored — useful for scripting, but see [Batch mode](#batch-mode---batch)
if you actually want datasources mapped without answering prompts.

## Batch mode (`--batch`)

For a large batch with many distinct datasources, answering a prompt for each
one is tedious. `--batch` reads the mapping from a JSON file instead, shows
one summary, and asks a single confirmation before writing anything:

```bash
export DATASOURCE_MAP_FILE=./datasource-map.json
./netops-dashboard-util.sh --batch import http://source-grafana.example.com:3000 "QA Root"
```

**Mapping file format** (see `datasource-map.json.example`):

```json
{
  "Src-Prometheus": "my-prometheus",
  "Src-MySQL": "my-mysql",
  "Src-TestData": "my-testdata"
}
```

- **Keys** are the *source* datasource's **name** (case-insensitive), exactly
  as shown in the `SOURCE DATASOURCE` column when you run the same import
  without `--batch` first. Using names (not UIDs) means the same file works
  unmodified across environments (dev/UAT/prod) that name their datasources
  consistently, even though the underlying UIDs differ per instance.
  - If the source is GitHub or local files (no live source Grafana to resolve
    a name from), key by the raw UID/reference shown in that column instead.
- **Values** are the *target* datasource's UID or name (case-insensitive).
- Any source datasource not listed is left unmapped (imported as-authored) —
  it won't block the run, but shows as `UNMAPPED` in the summary so you can
  catch it before confirming.

Sample run:

```
$ ./netops-dashboard-util.sh --batch import http://source-grafana.example.com:3000 "QA Root"
...
=== Batch mode: resolving datasource mapping from ./datasource-map.json ===
Target: netops-grafana @ portal.example.com
Source: http://source-grafana.example.com:3000

SOURCE DS UID/NAME                EXPECTED PLUGIN TYPE  USED BY (dashboards)  RESOLVED TARGET
-------------------------------  --------------------  --------------------  ---------------------------
Src-Prometheus (uid abc123)     prometheus            QA Overview           my-prometheus (uid xyz789)

Proceed with the import using the mapping above? [y/N] y
  QA Overview [QA Root]                              success
1/1 imported successfully from http://source-grafana.example.com:3000
```

If the mapping file references a target datasource that doesn't exist, the
run fails immediately with the exact bad entry called out — it never
silently skips it or partially imports:

```
Error: DATASOURCE_MAP_FILE references target datasource(s) that don't exist on this target. Fix the mapping file and re-run.
  - 'Src-Prometheus' maps to 'this-does-not-exist' in the mapping file, but no such target datasource exists
```

In a truly non-interactive context (no terminal — e.g. cron/CI), even the
single confirmation is skipped and the import proceeds automatically.

## Debug mode (`--debug`)

Add `--debug` anywhere in the arguments (or set `DEBUG=1`) to print every HTTP
request the tool makes, to stderr, as it happens — useful when diagnosing
connectivity or auth issues:

```bash
./netops-dashboard-util.sh --debug list
```

## Folder hierarchy manifest format

Used both for a GitHub repo's `deploy/folder-map.json` and for
`import <manifest.json> <dashboards-dir>` against local files:

```json
{
  "root": "Operational Reports",
  "root_dashboards": ["home.json", "device-detail.json"],
  "folders": [
    {"title": "Alarm Reports", "dashboards": ["alarm-log.json", "alarm-detail.json"]},
    {"title": "Asset Reports", "dashboards": ["current-assets.json"]}
  ]
}
```

- `root` — the top-level target folder name.
- `root_dashboards` — dashboard files that go directly in the root folder.
- `folders` — a list of one-level-deep subfolders, each with its own
  dashboard file list. Nesting is exactly one level under root; there is no
  deeper nesting in this manifest format.
- All filenames are resolved relative to the `<dashboards-dir>` argument (for
  a GitHub repo, that's the `dashboards/` directory at the repo root by
  convention).

If a repository has no `deploy/folder-map.json`, importing it falls back to a
flat import of every `.json` file found into one folder.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `TARGET_TYPE is not set...` | No target configured | Set `TARGET_TYPE` — see [Required: choosing a target](#required-choosing-a-target) |
| `TARGET_TYPE=standalone-grafana requires TARGET_GRAFANA_URL...` | Missing target URL | Set `TARGET_GRAFANA_URL` |
| `Failed to reach <url>...` | Source/target host unreachable, DNS typo, or network/firewall issue | Double-check the URL and network path |
| `Source returned HTTP 4xx/5xx...` | Bad credentials, wrong path, or (for a 3xx) an expired session | Re-check `SOURCE_GRAFANA_*`/`TARGET_GRAFANA_*` credentials; for a NetOps Portal target, run `logout` and retry |
| `no folder was given and this isn't an interactive terminal...` | Ran a live-instance import in a script/CI with no folder argument | Pass an explicit folder name/UID, or the literal `all` |
| `Nothing to import -- check the folder name/uid...` | Folder filter matched zero dashboards | Check the folder list printed just above the error, fix the filter |
| A dashboard shows "datasource not found" after import | Left a datasource unmapped, or mapped in a run where the target had no datasources configured yet | Re-run the import and map it, or create the datasource on the target first |
| Deleted/edited dashboard reappears unchanged in NetOps Portal's embedded Grafana | That specific dashboard is managed by a `GrafanaDashboard`/`GrafanaDatasource` Kubernetes custom resource (grafana-operator), which re-applies its declared state on a timer | See [Known limitations](#known-limitations) |

## Known limitations

- **Importing from another NetOps Portal instance (scenario e) requires that
  Portal's own admin/SSO credentials** (`SOURCE_PORTAL_USER`/
  `SOURCE_PORTAL_PASSWORD`) be available to whoever runs the import — there is
  no way to authenticate to Portal's `/pc/grafana` gateway with just a
  Grafana token or basic auth, since the gateway ignores `Authorization`
  headers entirely and only accepts a session obtained via its own SSO login
  (confirmed empirically). This is a deliberate security property of Portal's
  gateway, not a limitation of this tool — if you can't be given the source
  Portal's admin credentials, this scenario isn't possible without someone
  who has them running the import on your behalf.
- **Some dashboards/datasources in NetOps Portal's embedded Grafana may be
  managed by a Kubernetes operator** (`grafana-operator`, via
  `GrafanaDashboard`/`GrafanaDatasource` custom resources) as part of the
  platform's own seeded content. Anything managed this way will have its
  declared state re-applied on a timer (typically every 5 minutes) —
  deleting or manually editing it will get silently reverted. Dashboards you
  import through this tool are **not** affected by this (they aren't
  represented by any such CR), so this only applies to pre-existing seeded
  content, not anything you bring in yourself.
- Import operations write directly to the target via the Grafana API; there
  is no dry-run mode. Use `list <source>` first to preview what an import
  would pull in, and check the "N of M dashboard(s) already exist on the
  target and will be OVERWRITTEN" warning before confirming.
- Datasource secrets (passwords, tokens) are never round-tripped — `export`
  and datasource listings never contain secret values, since Grafana itself
  never returns them.

## Files in this repository

| File | Purpose |
|---|---|
| `netops-dashboard-util.sh` | The tool itself |
| `dashboard-connection.properties.example` | Template — copy to `dashboard-connection.properties` and fill in |
| `datasource-map.json.example` | Template for `--batch` mode's datasource mapping file |
| `README.md` | This file |
