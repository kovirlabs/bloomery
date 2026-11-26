# Design: multi-site Bloomery, `stack` mode

Step 1 of the [roadmap](../../roadmap.md). Date: 2026-11-26.

"Decided" marks what the project owner chose. "My call" marks choices the
author made to fill gaps; the owner can overrule any of them.

## Intent

Bloomery is to become a hosting platform for agencies: many Wrought sites
and apps on one server, safely separated, later managed from a browser
panel and by agents. Today it deploys exactly one site per server. This
step rebuilds the server layout so that a site is a self-contained unit
that can be added, upgraded, rolled back, backed up, restored and removed
without touching its neighbours. The later steps (action layer, MCP, panel)
all operate on that unit.

## Goals

- Many sites on one server, each addressed by its own domain.
- A site cannot reach another site's database, files or engine.
- Every operation is per site: deploy, upgrade with rollback, backup,
  restore, secret rotation, removal. Each site can run its own Wrought
  version.
- One noisy site cannot starve the others: memory and CPU limits per site.
- `make configure` stays idempotent; local, bare metal and cloud still
  differ only in inventory.
- The local target still starts with one command and no Ansible.

## Non-goals (this step)

- The action layer, MCP, the panel, accounts and permissions (steps 2-4).
- `shared-db` and `dedicated` modes (steps 5-6). The site model carries a
  `mode` field now so they can be added without another migration; only
  `stack` is accepted.
- Moving a site between servers. Restore into a new site covers it by hand.
- Per-site Linux users or SSH/SFTP access for clients.
- Automatic sizing or a scheduler that decides which server a site goes on.

## Anti-goals

- A shared database server in `stack` mode, even "for small sites". That is
  what `shared-db` mode is for; `stack` must mean what it says.
- A network that two sites are both attached to.
- Any operation on one site that restarts another site's engine or
  database. (Reloading the shared Caddy's configuration is allowed; it does
  not drop connections.)

## Constraints

- **Wrought:** `engine serve` needs its output folder inside the site
  folder, so each site keeps the working-copy layout of today's image
  (`/src` read-only source, `/site` working copy and published HTML,
  `/var/lib/wrought/media`). The image and its entry point do not change.
- **Ports 80 and 443** can belong to one process per server: one shared
  Caddy ("the edge").
- **Nothing is deployed for real yet**, so this is a clean break: no
  migration path from the single-site layout, and the single-site variables
  (`wrought_domain`, `wrought_root`...) are replaced, not kept as aliases.
- Open source tooling only; Debian and Ubuntu; container runtime only.

## Approaches

Decided: all three separation modes are wanted eventually; build `stack`
first.

| | `stack` (chosen for step 1) | `shared-db` (step 5) | `dedicated` (step 6) |
| --- | --- | --- | --- |
| Each site gets | Own engine, own Postgres container, own networks, volumes, secrets, limits | Own engine; own database and role in a shared Postgres | Own server |
| Separation | Strong | Medium | Strongest |
| Cost per site | An extra Postgres (roughly 150-300 MB of memory, an estimate) | Lowest | A VM |
| Independent upgrade and restore | Yes | Engine yes; a Postgres upgrade hits every site | Yes |

`stack` first because it gives real separation at modest cost and reuses
nearly everything built so far: today's Compose file, minus Caddy, is the
per-site unit.

## The design

### A site

A site has a **name** (`^[a-z][a-z0-9-]{1,30}$`; it names folders, the
Compose project and backup tags, and never changes). My call: names are
unique across an environment (one inventory), not just one server, so
secrets and backups can be keyed by site name alone and a site can later
move between an environment's servers. `make configure` checks this. and
these settings:

| Setting | Meaning | Default |
| --- | --- | --- |
| `domains` | Host names the site answers on; the first is canonical and becomes `ENGINE_PUBLIC_URL` | required |
| `tls` | `internal`, or an ACME email | the server's `tls_mode` |
| `src` | The site source folder on the control machine | required |
| `output` | `[site] output` in its `site.toml` | `public` |
| `image` | Which Wrought image it runs: `current` (the last `make image`) or a pinned tag | `current` |
| `memory_mb` | Memory for the whole site (engine and Postgres) | `768` |
| `cpus` | CPU share for the whole site | `1.0` |
| `mode` | Separation mode; only `stack` is accepted | `stack` |
| `state` | `present` or `absent` | `present` |
| `backups` | Include in nightly backups | `true` |

Sites are listed per host in the inventory, as a map keyed by name:

```yaml
forge:
  ansible_host: 192.0.2.10
  tls_mode: ops@agency.example
  sites:
    acme:
      domains: [www.acme.example, acme.example]
      src: ~/sites/acme
    harbour:
      domains: [harbour.example]
      src: ~/sites/harbour
      memory_mb: 1536
      image: "wrought:aafdca73abd8"
```

My call: a map on the host rather than a file per site, so one inventory
file still describes a whole server. The action layer (step 2) will likely
move this to a registry on the server; the shape of a site stays the same.

### On the server

```text
/opt/bloomery/
  edge/                 compose.yml, Caddyfile, sites/<name>.caddy
  sites/<name>/         compose.yml, .env (0600), src/, previous-image
/srv/bloomery/          the data disk on cloud hosts
  edge/caddy/           certificates
  www/<name>/           the site's working copy and published HTML
  sites/<name>/
    postgres/  media/
  backups/
    restic/             one repository for the server
    staging/<name>/     the latest dump of each site
```

- **Per-site Compose project** `site-<name>`: `postgres`, `prepare`,
  `wrought`, from one shared template `compose/site.yml` (today's
  `compose.yml` without Caddy). Two networks per project, both private to
  it: `db` (engine and Postgres) and `edge` (engine and the shared Caddy).
  Postgres is on `db` only.
- **The edge** is Compose project `edge`: one Caddy. It joins every site's
  `edge` network and no other; it mounts `/srv/bloomery/www` read-only
  and serves each site's files from `<name>/<output>`. Working copies live
  in their own tree so that this one mount shows Caddy no database and no
  media folder, and a new site needs no new mount (so no restart). Its Caddyfile
  imports `sites/*.caddy`; each site's file is today's site block with that
  site's domains, TLS mode, root and upstream. Extra domains redirect to
  the canonical one.
- **Separation:** no two sites share a network, a volume, a database
  server, a secret or an env file. Site engines run as today: non-root,
  read-only root filesystem, all capabilities dropped. Caddy is the only
  container that touches more than one site, and it has read-only access
  to the working copies (site source and published HTML) and nothing else.
- **Adding or removing a site** does not restart other sites. Caddy is
  attached to the new site's `edge` network while running and its
  configuration is reloaded (a reload keeps existing connections). My call:
  the edge's own Compose file is also rewritten with the current network
  list, so a server reboot or a Caddy upgrade comes back fully attached.
- **Limits:** `memory_mb` is split between engine and Postgres (my call:
  60% Postgres, 40% engine, each with a floor of 256 MB) and enforced with
  Compose memory limits; `cpus` applies to each of the two. Postgres tuning
  is computed from the site's Postgres allotment instead of the host's RAM.
- **Scale:** designed for up to about 100 sites on a server (my call).
  Two networks per site would exhaust Docker's default address pools at
  around 15 sites, so the `docker` role sets `default-address-pools` to
  hand out small networks (a /27 each from a private /16).
- **Capacity check:** `make configure` warns when the sites' `memory_mb`
  add up to more than 80% of the host's RAM. My call: a warning, not a
  refusal; overcommitting is the operator's decision.
- **Removal:** `state: absent` stops the site, takes a final backup tagged
  `removed`, detaches it from the edge, and deletes its config. My call:
  its data folders are set aside under `/srv/bloomery/removed/<name>-<date>/`
  rather than deleted. Deleting a client's data should never be a side
  effect of editing a list. `make purge-site TARGET=x SITE=acme CONFIRM=yes`
  deletes the set-aside data and the site's snapshots; until then the
  `removed` snapshot is exempt from retention and the name cannot be reused.
- **Sites the inventory does not list:** deleting a site from the map is
  not the same as `state: absent`. My call: `make configure` compares the
  server's sites with the inventory and stops, naming them, if the server
  has one the inventory lacks. Nothing is removed or left running
  unnoticed by omission.

### Secrets

One SOPS file per site: `ansible/secrets/<env>/<site>.sops.yml` (database
password, engine key, SMTP URL), plus `ansible/secrets/<env>/_shared.sops.yml`
for what the environment's servers share (the restic repository key and
its credentials). `make secrets TARGET=x SITE=acme` creates a site's file.
My call: files per site, so a site can later be handed over or moved
without touching the others' secrets.

### Operations

Every existing operation takes a site:

```sh
make configure TARGET=forge              # the server and every site
make configure TARGET=forge SITE=acme    # one site only (fast)
make upgrade   TARGET=forge SITE=acme    # back up, new image, migrate, check, roll back on failure
make backup    TARGET=forge [SITE=acme]
make restore   TARGET=forge SITE=acme CONFIRM=yes [SNAPSHOT=id]
make rotate-secrets TARGET=forge SITE=acme
```

- **Roles:** `common`, `hardening`, `docker` are unchanged. `edge` replaces
  `caddy` (the shared Caddy). A new `site` role replaces `postgres` and
  `wrought` and is applied once per site. `backups` installs the scripts
  and timer once; the scripts take a site name.
- **Upgrade:** `make image` still builds one image; a site with
  `image: current` moves to it when that site is upgraded (my call: not on
  a plain `configure`, which only loads an image for a site that has none,
  so applying a setting never upgrades a client by surprise). A pinned
  site is upgraded by changing its pin and running `make upgrade`; with an
  unchanged pin, upgrade says so and does nothing.
- **Image archives:** a pinned tag must be loadable on a new or rebuilt
  server, so `make image` keeps the archives of the last five builds
  instead of only the latest (my call), and the site role fails with a
  clear message when a site's image is neither on the server nor among the
  archives. Upgrading all sites is a loop, one site at a time,
  stopping at the first failure. Rollback is per site, as today.
- **Backups:** one restic repository per server. Each site's dump and media
  are a snapshot tagged with the site name; retention, the restore check
  and `restore` work per site. Snapshots store paths relative to the site
  (`db/wrought.dump`, `media/...`), not absolute ones, so a snapshot can be
  restored into a differently named site or another server:
  `make restore SITE=acme-copy FROM=acme`. My call: built in now, because
  retrofitting it would strand older snapshots. The nightly timer walks the sites one after
  another; one site failing does not stop the rest, and the run reports
  which failed.
- **Health check:** each site is checked through the edge on its canonical
  domain, as today.

### Local Docker

`make up` still gives a working site at `https://localhost` with no Ansible:
it runs the two Compose files (`compose/site.yml` as site `local`, and
`compose/edge.yml`) with local defaults. `compose/compose.yml` goes away.
My call: keep the one-command promise by having `make up` and a short
`compose/README` cover the two-file invocation, rather than keeping a
third, single-file variant that would drift from what servers run.

### Google Cloud

The `gcp-host` module is unchanged (a server is a server). The `inventory`
module no longer writes a domain; it takes a `sites` map and passes it
through, with `<name>.<ip>.sslip.io` offered as a domain helper for trials.

### Testing

The container test host stays the proof. My call: the acceptance run is a
script (`make acceptance`), not a checklist, because every later step
(action layer, panel) has to keep passing it. It runs:

1. Configure a blank test host with two sites; both answer on their own
   host names; a second run reports no changes.
2. From inside site A's engine container, site B's Postgres and engine are
   unreachable by name and by address, and B's files are not mounted.
3. Upgrade A to a broken image: A rolls back; B's containers were never
   restarted (same start times) and B answered throughout.
4. Break A's data and restore it; B's data is unchanged.
5. Add a third site; A and B's containers are not restarted.
6. Remove a site: it stops answering, its data is set aside, the others
   are untouched.

## Left to the builder

- Exact variable names, file templates and task layout inside the roles.
- How Caddy is attached to a new site's network (a `docker network connect`
  plus the rewritten Compose file, or Compose alone if it can do it without
  recreating the container).
- How the per-site loop is expressed in Ansible (a role applied in a loop,
  or a play per site).
- The wording of warnings and errors.
- Updating the README, `docs/gcp.md` and the example inventories to match.
