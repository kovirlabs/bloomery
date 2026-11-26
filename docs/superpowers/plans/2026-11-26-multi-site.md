# Multi-site Bloomery (`stack` mode) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Many Wrought sites on one server, each a self-contained unit that can be added, upgraded, rolled back, backed up, restored and removed without touching its neighbours.

**Architecture:** Each site is its own Compose project (`site-<name>`: Postgres, `prepare`, the engine) with two private networks. One shared Caddy (project `edge`) owns ports 80/443, is attached to every site's `edge` network by a script, and serves each site's files from one read-only mount of the working-copy tree. Ansible applies a `site` role once per site from a `sites` map in the inventory.

**Tech Stack:** Docker Compose, Caddy 2, PostgreSQL 17, Ansible (community.docker, community.sops), restic, SOPS + age, OpenTofu, bash.

**Spec:** `docs/superpowers/specs/2026-11-26-multi-site-design.md` (read it first; it is the authority). Background: `README.md`, `docs/roadmap.md`.

## Global Constraints

- Clean break: the single-site layout, its variables (`wrought_domain`, `wrought_root`, `wrought_data_root`...), `compose/compose.yml`, and the `caddy`, `postgres`, `wrought` roles are replaced, not aliased.
- The Wrought image and `image/wrought-entrypoint.sh` do not change (`/src` read-only, `/site` working copy, `/var/lib/wrought/media`).
- Do not modify anything in `../wrought`.
- No commits: the owner has not asked for any. Leave the work in the tree.
- `make lint` passes (ansible-lint `production` profile, `docker compose config`).
- A second `make configure` on an unchanged host reports `changed=0`.
- No operation on one site restarts another site's engine or Postgres. Reloading Caddy's configuration is allowed; recreating or restarting the Caddy container is allowed only when the edge itself changes (its image, its Compose file).
- No two sites share a network, a volume, a database server, a secret or an env file.
- Site name: `^[a-z][a-z0-9-]{1,30}$`, unique across the inventory.
- Debian and Ubuntu; container runtime only; `mode` accepts only `stack`.
- Comments and messages in the plain style of the existing files.

## Names every task uses

| Thing | Value |
| --- | --- |
| Config root / data root (Ansible vars) | `bloomery_root: /opt/bloomery`, `bloomery_data_root: /srv/bloomery` |
| Edge config | `{{ bloomery_root }}/edge/` (`compose.yml`, `Caddyfile`, `sites/<name>.caddy`) |
| Site config | `{{ bloomery_root }}/sites/<name>/` (`compose.yml`, `.env` 0600, `src/`, `previous-image`) |
| Working copy (Caddy sees this tree only) | `{{ bloomery_data_root }}/www/<name>/` |
| Site data | `{{ bloomery_data_root }}/sites/<name>/{postgres,media,dump}` |
| Certificates | `{{ bloomery_data_root }}/edge/caddy` |
| Backups | `{{ bloomery_data_root }}/backups/restic` (one repository per server) |
| Set-aside data of removed sites | `{{ bloomery_data_root }}/removed/<name>-<YYYYMMDD-HHMMSS>/` |
| Compose projects | `site-<name>`, `edge` |
| Networks | `site-<name>-db` (`internal: true`), `site-<name>-edge` (label `io.bloomery.edge=true`) |
| Engine's alias on its edge network | `site-<name>` (Caddy upstream `site-<name>:4400`) |
| Edge container name | `bloomery-edge` |
| Site list on a server | the folders under `{{ bloomery_root }}/sites/` |
| Secrets | `ansible/secrets/<env>/<site>.sops.yml` (`secret_postgres_password`, `secret_engine_key`, `secret_smtp_url`), `ansible/secrets/<env>/_shared.sops.yml` (`secret_restic_password`, `secret_restic_env`) |
| Site defaults (`site_defaults` in `group_vars/all.yml`) | `tls: "{{ tls_mode }}"`, `output: public`, `image: current`, `memory_mb: 768`, `cpus: 1.0`, `mode: stack`, `state: present`, `backups: true` |
| Memory split | Postgres `max(256, floor(memory_mb * 0.6))`, engine `max(256, memory_mb - postgres)`; `memory_mb` below 512 is refused |
| Docker address pools | `default-address-pools: [{base: "10.200.0.0/16", size: 27}]` |
| Make variables | `TARGET`, `SITE`, `FROM`, `SNAPSHOT`, `CONFIRM` |

Spec deviation, decided here: Caddy is attached to site networks by `scripts/edge-attach.sh` (idempotent `docker network connect` for every network labelled `io.bloomery.edge=true`, then `caddy reload`), not by rewriting the edge Compose file, because a changed Compose file would recreate the Caddy container on the next `up`. A oneshot systemd unit runs the same script after Docker starts, which covers reboots and a recreated Caddy.

## Review Focus

1. Two sites claim the same domain, or a name is invalid or duplicated: `make configure` stops before changing the server, naming the sites. (Task 2)
2. A listed site has no secrets file: stop before changing anything, naming the `make secrets` command. (Task 2)
3. `memory_mb` below 512, or `mode` other than `stack`: refused with the reason. (Task 2)
4. The server reboots (or Docker restarts): every site comes back and Caddy routes to each without anyone running a command. (Task 8)
5. `restore` from a snapshot or source site that does not exist: fails and leaves the target's current database and media untouched. (Task 5)

---

### Task 1: Compose units and the local target

**Files:**
- Create: `compose/site.yml`, `compose/edge.yml`, `compose/local/local.caddy`, `scripts/edge-attach.sh`
- Modify: `compose/Caddyfile`, `Makefile` (`up`, `down`, `logs`, `seed`, `admin`, `lint`)
- Delete: `compose/compose.yml`

**Interfaces:**
- Produces: `compose/site.yml` driven by env `SITE_NAME`, `WROUGHT_IMAGE`, `POSTGRES_IMAGE`, `SRC_DIR`, `WWW_DIR`, `MEDIA_DIR`, `POSTGRES_DIR`, `POSTGRES_PASSWORD`, `ENGINE_SECRET_KEY`, `ENGINE_PUBLIC_URL`, `ENGINE_SMTP_URL`, `ENGINE_MEMORY`, `POSTGRES_MEMORY`, `SITE_CPUS`, `PG_*`, `RESTART_POLICY`, each with a local default (`SITE_NAME` defaults to `local`; the three dirs default to named volumes).
- Produces: `compose/edge.yml` driven by `CADDY_IMAGE`, `CADDYFILE`, `EDGE_SITES_DIR` (default `./local`), `WWW_ROOT` (default: the local site's www volume), `CADDY_DATA`, `HTTP_BIND`, `HTTPS_BIND`; container name `bloomery-edge`.
- Produces: Caddy snippet `(wrought_site)` in `compose/Caddyfile` taking `{args[0]}` = file root inside the container and `{args[1]}` = upstream. A site file is: the site address(es), a `tls` line, `import wrought_site <root> <upstream>`, and redirect blocks for extra domains. The Caddyfile ends with `import sites/*.caddy`.
- Produces: `scripts/edge-attach.sh` (no arguments; exit 0 when Caddy is attached to every labelled network and reloaded; prints one line per network it newly attached).

- [ ] **Step 1:** Write `compose/site.yml` from today's `compose.yml` without Caddy: project name `site-${SITE_NAME}`, the two networks named and labelled as in the table, Postgres on `db` only, the engine on both with alias `site-${SITE_NAME}` on `edge`, `mem_limit` and `cpus` on Postgres and the engine, keep every hardening option and health check.
- [ ] **Step 2:** Move the site block of `compose/Caddyfile` into the `(wrought_site)` snippet; keep the global options; add `import sites/*.caddy`. Write `compose/local/local.caddy` for `localhost` with `tls internal`.
- [ ] **Step 3:** Write `compose/edge.yml` and `scripts/edge-attach.sh`.
- [ ] **Step 4:** Point `make up` at site, then edge, then `scripts/edge-attach.sh`; fix `down`, `logs`, `seed`, `admin`, `lint`. Remove the old `wrought` project and its volumes first (`docker compose -p wrought down -v`; it is a leftover test stack).
- [ ] **Step 5: Verify.** Run `make up && make seed`. Expected: `curl -sk https://localhost/` and `/articles/why-wrought-iron-lasts/` return 200, `/admin/` 303, `/.engine-manifest.json` 404. Then `docker compose -p site-local exec -T wrought engine content set --site /site article why-wrought-iron-lasts --set title="Edited"` and within 3 s the page title contains `Edited`. `docker run --rm -v $PWD/compose:/c:ro caddy:2.11.8-alpine caddy validate --config /c/Caddyfile` says `Valid configuration` (mount `compose/local` as `/c/sites`).

### Task 2: The site model, validation and secrets

**Files:**
- Modify: `ansible/group_vars/all.yml`, `ansible/tasks/secrets.yml`, `scripts/secrets.sh`, `scripts/testhost.sh`, `Makefile`, `ansible/inventories/local/hosts.yml`, `ansible/inventories/baremetal/hosts.example.yml`, `.gitignore`
- Create: `ansible/tasks/sites-validate.yml`, `ansible/tasks/site-secrets.yml`, `test/validate.sh`, `test/inventories/` (one small inventory per failure case)

**Interfaces:**
- Produces: fact `bloomery_sites`: a dict name -> site with `site_defaults` merged in, plus computed `postgres_memory_mb`, `engine_memory_mb`, `canonical_domain`. Fact `bloomery_sites_selected`: the names to act on (all present sites, or just `SITE` when `-e site_only=<name>` is passed; an unknown `site_only` fails).
- Produces: `ansible/tasks/site-secrets.yml`, included with `site_name`; sets `site_secrets` (a dict with the three keys) from `secrets/<env>/<site_name>.sops.yml`. For `bloomery_env == "local"` with no file it uses the public development values.
- Produces: `scripts/secrets.sh new <env> [site]` (no site: `_shared`), `rotate-db <env> <site>`, `edit <env> [site]`; `make secrets TARGET=x [SITE=y]`.
- Produces: the test host inventory with two sites, `alpha` (`alpha.localhost`) and `beta` (`beta.localhost`, `memory_mb: 1024`), both `tls: internal`, `src` = the starter `site/`; `make testhost-up` creates `_shared`, `alpha` and `beta` secrets with the throwaway age key.

- [ ] **Step 1: Write the failing test** `test/validate.sh`: for each inventory in `test/inventories/`, run `ansible-playbook playbooks/site.yml --tags validate` and assert a non-zero exit and the expected phrase: `bad-name.yml` -> `site name`, `dup-domain.yml` -> `same domain`, `low-memory.yml` -> `512`, `bad-mode.yml` -> `stack`, `no-secrets.yml` -> `make secrets`, `no-domain.yml` -> `domains`. `good.yml` exits 0. The validation tasks run on localhost facts only, with no connection to the host.
- [ ] **Step 2:** Run `test/validate.sh`. Expected: FAIL (no `validate` tag yet).
- [ ] **Step 3:** Rewrite `group_vars/all.yml` for the names table; write `tasks/sites-validate.yml` (tagged `validate`, `always`) and `tasks/site-secrets.yml`; rework `tasks/secrets.yml` to load `_shared`; update `secrets.sh`, `testhost.sh`, the inventories and the Makefile.
- [ ] **Step 4:** Run `test/validate.sh`. Expected: PASS, seven cases.

### Task 3: Docker address pools and the `edge` role

**Files:**
- Modify: `ansible/roles/docker/defaults/main.yml`, `ansible/roles/hardening/` (audit path `{{ bloomery_root }}`)
- Create: `ansible/roles/edge/{tasks,templates}/` (installs `edge/compose.yml`, `Caddyfile`, `.env`, `/usr/local/sbin/bloomery-edge-attach` from `scripts/edge-attach.sh`, `bloomery-edge-attach.service`)
- Delete: `ansible/roles/caddy/`

**Interfaces:**
- Consumes: `compose/edge.yml`, `compose/Caddyfile`, `scripts/edge-attach.sh` (Task 1).
- Produces: a running `bloomery-edge` with an empty `sites/` folder; handler-free (it runs before any site exists). Later tasks call `/usr/local/sbin/bloomery-edge-attach` after writing a site's `.caddy` file.

- [ ] **Step 1:** Add `default-address-pools` to `docker_daemon_config`.
- [ ] **Step 2:** Write the role: folders, files, `docker_compose_v2` with `dependencies: false`, the systemd unit (`After=docker.service`, `WantedBy=multi-user.target`, enabled).
- [ ] **Step 3: Verify** on a fresh test host with a temporary playbook order `common, hardening, docker, edge`: `docker inspect bloomery-edge` is healthy, `curl -sk https://localhost:8443/` gets a TLS answer (any status), `docker network inspect` of a new test network shows a `/27` inside `10.200.0.0/16`.

### Task 4: The `site` role and `site.yml`

**Files:**
- Create: `ansible/roles/site/{tasks,templates,defaults}/` (`tasks/main.yml` dispatching on `site.state`, `tasks/present.yml`, `templates/env.j2`, `templates/site.caddy.j2`), `ansible/tasks/sites-apply.yml`, `ansible/tasks/sites-orphans.yml`, `test/acceptance.sh`
- Modify: `ansible/playbooks/site.yml`, `Makefile` (`configure` passes `site_only` when `SITE` is set; new `acceptance` target)
- Delete: `ansible/roles/postgres/`, `ansible/roles/wrought/`

**Interfaces:**
- Consumes: `bloomery_sites`, `bloomery_sites_selected`, `site-secrets.yml` (Task 2); the edge (Task 3); `compose/site.yml` (Task 1).
- Produces: role `site`, applied with vars `site_name` and `site` (one entry of `bloomery_sites`). Optional vars: `site_image_pin` (use this image ID or tag; used by rollback), `site_upgrade` (bool, default false: when false an existing site keeps the image in its `.env`; a site with no `.env` gets its `image`), `site_force_prepare` (bool). After the role: the site answers through the edge on its canonical domain, and `{{ bloomery_root }}/sites/<name>/previous-image` holds the image it replaced, if any.
- Produces: `test/acceptance.sh` with a `check_*` function per acceptance item and a `main` that runs those given as arguments or all; later tasks add functions. Helpers: `site_get <site> <path>` (curl through `https://<site>.localhost:8443` with `--resolve`), `started_at <site> <service>` (container start time on the test host).

- [ ] **Step 1: Write the failing checks** in `test/acceptance.sh`: `check_two_sites` (after `make configure TARGET=testhost`, `site_get alpha /` and `site_get beta /` are 200, and a request for `gamma.localhost` is not answered with either site's content) and `check_idempotent` (a second configure prints `changed=0`).
- [ ] **Step 2:** Run `test/acceptance.sh check_two_sites`. Expected: FAIL.
- [ ] **Step 3:** Write the role's `present` path, in this order: folders with the owners the current `wrought` role uses; sync `src`; resolve the image (`current` -> `wrought_image_tag` from `build/image.yml`, else the pinned tag; load its archive `build/wrought-<12 hex>.tar` if the server lacks it; fail clearly when neither exists); Postgres tuning from `site.postgres_memory_mb` (the current `postgres` role's formulas); `compose.yml` and `.env`; start Postgres; run `prepare` on first deploy or when the site source or image changed; restart the engine after a source change; start the engine (`dependencies: false`); write `sites/<name>.caddy`; run `bloomery-edge-attach`; check the site through the edge on `canonical_domain` as the current `caddy` role does (and the certificate when `tls` is not `internal`).
- [ ] **Step 4:** Write `tasks/sites-orphans.yml` (fail, naming them, when `{{ bloomery_root }}/sites/` has a folder for a name not in `bloomery_sites`; skipped when `site_only` is set), the capacity warning (sum of `memory_mb` over 80% of `ansible_facts.memtotal_mb`), `tasks/sites-apply.yml` (loop `include_role: site` over `bloomery_sites_selected`), and the new `playbooks/site.yml`: validate, secrets, `common`, `hardening`, `docker`, `edge`, orphans, sites, `backups`. With `site_only` set, only validate, secrets and that site run.
- [ ] **Step 5:** Run `make testhost-up && test/acceptance.sh check_two_sites check_idempotent`. Expected: PASS. Also `make configure TARGET=local` twice: second run `changed=0`, `https://localhost/` 200.
- [ ] **Step 6:** Add and pass `check_orphan`: create an empty folder `{{ bloomery_root }}/sites/ghost` on the test host; configure fails with `ghost` in the message; remove the folder.

### Task 5: Backups and restore per site

**Files:**
- Modify: `ansible/roles/backups/` (scripts renamed `bloomery-backup`, `bloomery-restore`; units `bloomery-backup.{service,timer}`), `ansible/playbooks/backup.yml`, `ansible/playbooks/restore.yml`, `Makefile`

**Interfaces:**
- Produces: `bloomery-backup [--site NAME] [--tag TAG]`: for each site (or the one named) with a folder under `{{ bloomery_root }}/sites/` and `backups: true` (the role writes the list to `/etc/bloomery/backup-sites`), dump to `sites/<name>/dump/wrought.dump`, then from inside `sites/<name>/` run `restic backup --tag bloomery --tag site=<name> dump media` (relative paths), per-site retention with `--keep-tag pre-upgrade --keep-tag removed`, and the scratch-database restore check. A failing site does not stop the others; exit status is non-zero if any failed, and the last lines list failures.
- Produces: `bloomery-restore --site NAME [--from NAME] [--snapshot ID] [--db-only]`: `--from` defaults to `--site`; the snapshot is looked up by tag `site=<from>`. Loads into a scratch database and swaps only after success, as today.
- Produces: `make backup TARGET=x [SITE=y]`, `make restore TARGET=x SITE=y CONFIRM=yes [FROM=z] [SNAPSHOT=id]` (`SITE` required).

- [ ] **Step 1: Write the failing checks:** `check_restore` (seed alpha and beta; back up; change an article title in alpha and delete one of alpha's media folders; `make restore SITE=alpha CONFIRM=yes`; alpha's title and media are back; beta's engine and Postgres `started_at` are unchanged and beta's title is unchanged), `check_restore_from` (change beta's title, back up, restore beta's snapshot into alpha with `FROM=beta`; alpha shows beta's title), `check_restore_missing` (`make restore SITE=alpha FROM=nosuch CONFIRM=yes` fails; alpha still answers 200 with the title it had).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Rework the role, scripts, playbooks and Makefile.
- [ ] **Step 4:** Run the three checks. Expected: PASS.

### Task 6: Upgrade, rollback, image archives, secret rotation

**Files:**
- Modify: `ansible/playbooks/upgrade.yml`, `ansible/playbooks/rotate-secrets.yml`, `scripts/image.sh`, `Makefile`
- Create: `test/images/{good,bad}/Dockerfile` (derived from `wrought:dev`; `bad` exits 1 on `serve`)

**Interfaces:**
- Consumes: role `site` with `site_upgrade: true` and `site_image_pin` (Task 4); `bloomery-backup --site X --tag pre-upgrade`, `bloomery-restore --site X --db-only` (Task 5).
- Produces: `make upgrade TARGET=x [SITE=y]`: one site, or every present site in name order, stopping at the first failure. Per site: backup, apply role with `site_upgrade: true`, on failure put the previous image back in `.env`, restore the database from the `pre-upgrade` snapshot, start, and fail naming the site. A pinned site whose pin equals what runs reports `nothing to upgrade` and is not restarted.
- Produces: `scripts/image.sh` keeps the five newest `build/wrought-*.tar`.
- Produces: `make rotate-secrets TARGET=x SITE=y`.

- [ ] **Step 1: Write the failing checks:** `check_upgrade_good` (build `test/images/good`, upgrade alpha to it by overriding `wrought_image_tag`/`wrought_image_archive`; alpha's `.env` names the new ID; beta's `started_at` unchanged), `check_upgrade_rollback` (upgrade alpha to `bad`: the command fails, alpha's `.env` names the image it had before, alpha answers 200 with its content, beta's `started_at` unchanged and beta answered 200 on every probe of a 1 s loop that ran throughout), `check_rotate` (rotate alpha's database password; alpha answers; beta's `started_at` unchanged).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Rework the playbooks, `image.sh` and the Makefile.
- [ ] **Step 4:** Run the three checks. Expected: PASS.

### Task 7: Removing and purging a site

**Files:**
- Create: `ansible/roles/site/tasks/absent.yml`, `ansible/playbooks/purge-site.yml`
- Modify: `Makefile` (`purge-site`), `ansible/tasks/sites-validate.yml` (a name with set-aside data cannot be `present`)

**Interfaces:**
- Produces: `state: absent`: final `bloomery-backup --site X --tag removed` (skipped if the site never started), `docker compose down` for the project, delete `sites/X.caddy` and reload Caddy, move `www/X` and `sites/X` data to `removed/X-<stamp>/`, delete `{{ bloomery_root }}/sites/X`. Idempotent: a second run changes nothing.
- Produces: `make purge-site TARGET=x SITE=y CONFIRM=yes`: deletes `removed/y-*` and `restic forget --tag site=y --prune`; refuses while the site is `present` in the inventory or without `CONFIRM=yes`.

- [ ] **Step 1: Write the failing checks:** `check_add_third` (add `gamma` to the test inventory and configure; `site_get gamma /` is 200; alpha and beta `started_at` unchanged), `check_remove` (set gamma `absent`; it stops answering; `removed/gamma-*` exists with its data; `restic snapshots --tag site=gamma,removed` lists one; alpha and beta untouched; a second configure is `changed=0`; setting it back to `present` is refused), `check_purge` (purge without `CONFIRM` fails; with it, `removed/gamma-*` and its snapshots are gone).
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the three checks. Expected: PASS.

### Task 8: Isolation, reboot and the full acceptance run

**Files:**
- Modify: `test/acceptance.sh`, `Makefile` (`acceptance`: fresh test host, every check in spec order, test host removed on success)

- [ ] **Step 1: Write the checks:** `check_isolation` (from alpha's engine container: `getent hosts postgres` resolves only to alpha's own Postgres address; beta's Postgres address on port 5432 and beta's engine address on 4400 time out or are refused, tried with bash `/dev/tcp`; `site-beta` does not resolve; no mount of the container shows a path containing `/beta`; alpha's `.env` and beta's `.env` share no secret value; from the edge container, `/srv/www` lists both sites and no `postgres` or `media` folder is visible anywhere), `check_limits` (`docker inspect` memory limits equal the computed split for alpha 768 and beta 1024), `check_reboot` (`docker restart bloomery-testhost`, wait for SSH; within 120 s alpha and beta answer 200 through the edge with no command run on the host).
- [ ] **Step 2:** Run them; fix what they find in the roles or scripts.
- [ ] **Step 3:** Run `make acceptance` from nothing. Expected: every check prints `ok`, exit 0.
- [ ] **Step 4:** `make lint` and `test/validate.sh`. Expected: both pass.

### Task 9: OpenTofu inventory, docs

**Files:**
- Modify: `tofu/modules/inventory/main.tf`, `tofu/envs/gcp-staging/{main,variables}.tf`, `tofu/envs/gcp-prod/{main,variables}.tf`, both `terraform.tfvars.example`, `README.md`, `docs/gcp.md`, `docs/roadmap.md` (tick step 1's boxes), the header comment of `site/site.toml`

**Interfaces:**
- Produces: inventory module variable `sites` (map of objects; `src` required, the rest optional); a site without `domains` gets `["<name>.<public_ip>.sslip.io"]`. The module no longer takes or writes a single domain; `gcp-host` drops its `domain` input and output. Environments default to one site, `main`, with `src` pointing at the starter site. Output `urls` lists each site's canonical URL.

- [ ] **Step 1:** Change the module and environments.
- [ ] **Step 2: Verify:** `tofu fmt -check -recursive tofu` and `tofu validate` in both environments (run OpenTofu from the `ghcr.io/opentofu/opentofu:1.10` image with `init -backend=false` and `TF_VAR_state_passphrase` set; `tofu` is not installed on this machine).
- [ ] **Step 3:** Rewrite the README and `docs/gcp.md` for sites (`SITE=`, the inventory `sites` map, per-site secrets, `make acceptance`, purge), keeping their current length and tone. State plainly what was tested and what was not.
