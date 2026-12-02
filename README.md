# Ingotyard

Formerly Bloomery (and the engine formerly Wrought), renamed 2026-11-28; a host
deployed under the old names: [docs/rename-2026-11.md](docs/rename-2026-11.md).

Ingotyard deploys [Hammerwright](https://github.com/kovirlabs/hammerwright)
sites to a local Docker host, a bare-metal server or a cloud VM. One
server runs many sites, each kept apart from the others, behind one shared
Caddy.
[OpenTofu](https://opentofu.org/) creates the infrastructure;
[Ansible](https://docs.ansible.com/) configures every machine the same way,
whatever it runs on. The application layer never knows which target it
landed on.

Hammerwright is where the site is forged; Ingotyard is the stack it is run
in, and it is meant to behave as predictably as flight software. One site's
failure stays inside that site, every change to a server is a checked and
recorded action, and the operator's controls stay reachable when things go
wrong. The same stack runs one site on a Raspberry Pi or many sites across
a fleet of servers.

Each site gets:

- its own engine and its own PostgreSQL, tuned to the site's memory limit;
- its own networks, volumes, secrets and env file, shared with no other site;
- nightly [restic](https://restic.net/) backups, each proved by restoring
  it into a scratch database;
- upgrades one site at a time, rolled back if the site is unhealthy;
- TLS from Caddy, by ACME or its own certificate;
- secrets encrypted in the repository with [SOPS](https://getsops.dev/) and age.

The same two Compose files run on a laptop and on a server, so `make up`
on your machine is the production stack in miniature.

**Ingotyard is new and has not run a production site.** It is tested on
local Docker and against a container standing in for a server; see
[Status](#status) and [what has not been tested](#checks).

The design is in [`spec/`](spec/) (the spec), the multi-site design
in [docs/superpowers/specs/](docs/superpowers/specs/2026-11-26-multi-site-design.md),
and where it is going in [docs/roadmap.md](docs/roadmap.md) and
[below](#where-it-is-going).

## Status

| Target | State |
| --- | --- |
| Local Docker | Works: `make up` (one site) |
| Bare metal (Debian, Ubuntu) | Works; tested against a container standing in for a server (`make acceptance`) |
| Google Cloud | Written and validated (`tofu validate`); not yet applied to a real project. See [docs/gcp.md](docs/gcp.md) |
| AWS | Not started |

Implemented: many sites per server in `stack` mode, the container runtime,
self-run Postgres per site tuned by its memory, a shared Caddy with ACME or
its own certificate, SOPS secrets per site, nightly restic backups per site
with a restore check, restore into the same or another site, per-site
upgrade with rollback, database password rotation, removing a site with
its data set aside.

Not yet: the `shared-db` and `dedicated` modes, `runtime: native` (systemd
units), managed databases and buckets (`gcp-extras`), bucket publishing
(Hammerwright has an S3 target; Ingotyard does not wire it up yet), the `monitoring` role, WAL archiving,
Molecule and CI.

## Where it is going

Ingotyard becomes a hosting platform for Hammerwright, and only for
Hammerwright: an agency or a hosting company runs many sites and apps on it,
kept safely apart. The steps are in [docs/roadmap.md](docs/roadmap.md):

- **An action layer:** a short, fixed list of operations on a server
  (create a site, back up, restore, upgrade, change a setting, read status),
  each checked against who may touch which site. The command line, a
  browser panel and AI assistants (through MCP) are its three clients, so
  nothing is implemented twice.
- **A panel** in the manner of cPanel or Plesk. It can be switched off
  entirely, leaving no process, port or credentials behind.
- **More separation modes:** sites sharing one PostgreSQL server, and sites
  or clients on servers of their own, managed as a fleet.
- **Traffic and edge:** a load balancer, adding and removing cloud hosts on
  AWS and Google Cloud within spend limits, and first-class Bunny and
  Cloudflare CDNs. Caddy gives way to Hammerwright's own edge server.
- **Hosts:** Debian for small machines such as a Raspberry Pi, and Rocky
  Linux for servers and cloud fleets. Ubuntu is no longer a primary target.

Its first real rollout is Hammerwright's v0.1.0 proving ground: several
sites on a test host, deployed and run by Ingotyard.

## Local Docker

Needs Docker, and the Hammerwright source beside this folder, in `../hammerwright`:

```sh
git clone https://github.com/kovirlabs/hammerwright
git clone https://github.com/kovirlabs/ingotyard && cd ingotyard
```

```sh
make up          # builds the image the first time, then starts the site and Caddy
make seed        # demo content
make admin EMAIL=you@example.org   # prints a link to choose a password
```

Open <https://localhost/> and accept Caddy's certificate once. Edit an
article at `/admin/`; the public page is rewritten on disk. `make down`
stops it, `make down V=1` also deletes its data.

`make up` runs the same two Compose files a server runs:
`compose/site.yml` as the site `local` (project `site-local`) and
`compose/edge.yml` (project `edge`, the Caddy in front), then attaches Caddy
to the site's network (`scripts/edge-attach.sh`). To serve your own site
instead of the starter in `site/`:

```sh
SRC_DIR=/path/to/my-site make up
```

Your site needs two settings to run behind Ingotyard, as in
`site/site.toml`: `[media] dir = "/var/lib/wrought/media"` and
`[auth] behind_proxy = true`.

## A server

The image is built here and shipped to the server as an archive, so no
registry is needed. The inventory lists the server's sites:

```yaml
forge:
  ansible_host: 192.0.2.10
  tls_mode: ops@agency.example       # ACME account email; or `internal`
  sites:
    acme:
      domains: [www.acme.example, acme.example]   # the first is canonical
      src: ~/sites/acme
    harbour:
      domains: [harbour.example]
      src: ~/sites/harbour
      memory_mb: 1536
      image: "hammerwright:aafdca73abd8"          # pinned; default `current`
```

Every setting and its default is in `ansible/group_vars/all.yml`
(`site_defaults`). A site name is 2-31 lower-case letters, digits and
hyphens, unique in the environment, and never changes.

```sh
make age-key                                   # once per person
make image                                     # build Hammerwright from ../hammerwright
cp ansible/inventories/baremetal/hosts.example.yml ansible/inventories/baremetal/hosts.yml
$EDITOR ansible/inventories/baremetal/hosts.yml
make secrets   TARGET=baremetal                # the backup key, shared by the servers
make secrets   TARGET=baremetal SITE=acme      # one file per site
make configure TARGET=baremetal                # blank machine to serving sites
```

`configure` checks the inventory before it touches the server: an invalid
or duplicate name, two sites on one domain, `memory_mb` below 512, a mode
other than `stack`, a site without a secrets file, or a site folder on the
server that the inventory does not list all stop it with the reason.

No spare machine? A container can stand in for one, with two sites:

```sh
make testhost-up
make configure TARGET=testhost     # https://alpha.localhost:8443/ and https://beta.localhost:8443/
make testhost-down
```

Day to day, every operation takes a site:

```sh
make configure TARGET=x [SITE=y]          # apply config or a changed site; safe to repeat
make image && make upgrade TARGET=x [SITE=y]   # new Hammerwright version, one site at a time; rolls back if unhealthy
make backup  TARGET=x [SITE=y]
make restore TARGET=x SITE=y CONFIRM=yes [SNAPSHOT=id]
make restore TARGET=x SITE=new FROM=y CONFIRM=yes     # another site's backup
make rotate-secrets TARGET=x SITE=y       # new database password
```

`configure` never moves a running site to a new image; `upgrade` does. A
site pinned to a tag moves when its pin changes; `make image` keeps the
archives of the last five builds so a pinned tag can be loaded on a new
server.

To remove a site, set `state: absent` on it and run `configure`: it takes a
last backup, stops the site, takes it off Caddy and moves its data to
`/srv/bloomery/removed/<name>-<date>/`. Its name stays taken until
`make purge-site TARGET=x SITE=y CONFIRM=yes` deletes that data and the
site's backups. Deleting a site from the inventory instead makes
`configure` stop and name it.

## Google Cloud

[docs/gcp.md](docs/gcp.md) goes from an empty project to a site with a real
certificate, with costs and teardown.

## How it fits together

```text
image/      Dockerfile for the Hammerwright image (built from the Hammerwright source)
compose/    site.yml (one site), edge.yml and Caddyfile (the shared Caddy)
site/       the starter site (Hammerwright's cms-site example)
ansible/
  group_vars/all.yml   every setting and its default, site_defaults
  inventories/         local, baremetal (hand-written), generated (by tofu)
  roles/               common hardening docker edge site backups
  playbooks/           site upgrade backup restore rotate-secrets purge-site
  secrets/<env>/       _shared.sops.yml and <site>.sops.yml, encrypted with age
tofu/
  modules/gcp-host     network, firewall, VM, data disk, static IP
  modules/inventory    writes ansible/inventories/generated/<env>.yml
  envs/                gcp-staging, gcp-prod
scripts/    image.sh, secrets.sh, testhost.sh, edge-attach.sh
test/       validate.sh (inventory checks), acceptance.sh (the test host run)
```

- **A site is a Compose project.** `compose/site.yml` runs as is on a
  laptop. On a server Ansible copies it to `/opt/bloomery/sites/<name>/`
  and writes a `.env` beside it with that site's values. Start order is
  built in: Postgres is healthy, then `prepare` (migrations and a build),
  then the engine.
- **Separation.** Each site has two networks of its own: `db` (Postgres and
  the engine, no way out) and `edge` (the engine and Caddy). No two sites
  share a network, a volume, a database server, a secret or an env file,
  and each has memory and CPU limits (`memory_mb`: 60% Postgres, 40% the
  engine).
- **One Caddy, the edge.** It owns ports 80 and 443, joins every site's
  `edge` network and no other, and imports one file per site
  (`/opt/bloomery/edge/sites/<name>.caddy`). Adding a site attaches Caddy
  to its network and reloads it; no other site restarts. A boot unit
  re-attaches it after a restart.
- **A working copy of the site.** The engine needs its output folder inside
  the site folder, so the site source is mounted read-only and `prepare`
  copies it into `/srv/bloomery/www/<name>`; the engine publishes into that
  copy and Caddy serves files from it. Caddy sees that tree only, never a
  database or media folder.
- **Pinned image.** Each site's `.env` names its image by ID, not by tag.
- **Data apart from the machine.** Databases, working copies, media,
  certificates and local backups live under `/srv/bloomery`, which on cloud
  hosts is a separate disk that survives a rebuild of the VM.
- **Secrets.** `ansible/secrets/<env>/*.sops.yml` are decrypted on your
  machine at run time and written to root-only env files on the host.

## Backups

Each night the host backs up every site in turn: it dumps the site's
database, sends the dump and the media folder to the server's restic
repository as one snapshot tagged `site=<name>`, applies that site's
retention, and loads the dump from the repository into a scratch database
to prove it restores. One site failing does not stop the others; the run
reports which failed. Snapshots hold paths relative to the site, so
`FROM=` can restore one site's backup into another.

By default the repository is on the host's data disk, which protects
against mistakes but not against losing the disk. For anything real, point
it elsewhere in the inventory and put the credentials in the shared secrets
file:

```yaml
restic_repository: "s3:https://s3.eu-central-003.backblazeb2.com/my-bucket/forge"
# make edit-secrets TARGET=x
secret_restic_env:
  AWS_ACCESS_KEY_ID: "..."
  AWS_SECRET_ACCESS_KEY: "..."
```

## Checks

```sh
make lint          # ansible-lint, compose config, Caddyfile, tofu fmt
test/validate.sh   # the inventory checks, against test/inventories/
make acceptance    # a fresh test host, two sites, every acceptance check, then removed
```

`make acceptance` takes about half an hour. It configures two sites and
checks that a second run changes nothing; that one site cannot reach the
other's database, engine, files or secrets; the memory limits; an upgrade,
and the rollback of a broken one while the other site keeps answering; a
restore, a restore from the other site, and a refused restore from a
missing one; a password rotation; adding a third site and removing it,
with its data set aside, and purging it; a refused run when the server has
a site the inventory lacks; and that both sites come back after a reboot.
None of those operations may restart the other site's containers.

What has not been tested: a real cloud VM, a real ACME certificate, a
remote restic repository, and more than three sites on one server.

## Licence

Ingotyard is dual-licensed under [MIT](LICENSE-MIT) or
[Apache-2.0](LICENSE-APACHE), at your option. It stays under these
licences when Hammerwright moves to AGPL-3.0-or-later before its v0.1.0.
