# Ingotyard roadmap

Where Ingotyard is going after the first build (local Docker, bare metal,
Google Cloud; one site per server). Decisions recorded here were made with
the project owner on 2026-11-26; anything marked *open* is not decided.

## The goal

A hosting platform for Hammerwright, and only Hammerwright: an agency can run many
Hammerwright sites and apps, safely separated, and manage them from a browser
panel in the manner of cPanel or Plesk. An agent can operate the same
stack through MCP. The panel can be switched off entirely for hardening.

## The pieces

| Piece | What it is | Where it lives |
| --- | --- | --- |
| Hammerwright | The engine and its content admin (`/admin/`). Knows nothing about servers. | The Hammerwright repo |
| Ingotyard | Creates servers (OpenTofu) and configures them (Ansible). | This repo |
| Action layer | A fixed list of operations on a server (create site, back up, restore, upgrade, change a setting, read status), each checked against who may touch which site. The only way anything changes a running server. | This repo |
| Panel | The browser UI over the action layer. A toggle: off means not installed. | `panel/` in this repo |
| Agent access | `AGENTS.md` describing the stack, and an MCP server over the action layer. | This repo |

The panel, the command line and the MCP server are three clients of the
action layer. Nothing is implemented twice, and the action list is the
security boundary for people and agents alike.

The panel stays in this repo while its interface to Ingotyard is still
moving. It moves to its own repo if it gets its own release schedule or
contributors, or needs to manage stacks Ingotyard did not deploy.

## Separation modes

How one site is kept apart from another. All three are wanted; a site
picks its mode.

| Mode | Each site gets | Separation | Status |
| --- | --- | --- | --- |
| `stack` | Its own engine, its own Postgres container, its own networks, volumes, secrets and resource limits, on a shared server behind one shared Caddy | Strong | **Step 1** |
| `shared-db` | Its own engine; its own database and login inside one Postgres shared by the server's sites | Medium; most sites per server | Step 5 |
| `dedicated` | Its own server | Strongest | Step 6 |

## Steps

Each step gets its own design and plan before it is built.

1. **Multi-site, `stack` mode.** Many sites on one server, each its own
   Compose project; one shared Caddy routing by domain. Per-site deploy,
   upgrade, rollback, backup and restore.
   Design: [superpowers/specs/2026-11-26-multi-site-design.md](superpowers/specs/2026-11-26-multi-site-design.md).
   - [ ] Two sites on one server; upgrading or restoring one leaves the other untouched
   - [ ] A site cannot reach another site's database, files or engine
2. **Action layer.** A small privileged helper on the server exposing the
   fixed action list, and a command line for it. The helper reuses the
   Ansible roles and the backup scripts; it does not reimplement them.
   - [ ] Every `make` operation on a site is also one action call on the server
3. **Agent access.** `AGENTS.md`, and an MCP server over the action layer.
   - [ ] An agent creates a site, deploys a change and restores a backup using MCP tools alone
4. **Panel.** Accounts with two-factor sign-in, per-site permissions
   (agency staff see every site; a client sees their own), site health,
   actions, settings. Its own port and login, reachable only from allowed
   addresses. Installed and removed by one setting.
   - [ ] With the panel off, the server has no panel process, port or credentials
5. **`shared-db` mode.** A shared Postgres per server; sites get a database
   and a role.
6. **`dedicated` mode and fleets.** A site, or a client, on its own server;
   one panel managing several servers. Hardware changes (machine size,
   disk) happen here, because a server cannot safely resize itself.
7. **Carried over from the first build:** AWS, `runtime: native`, managed
   databases and buckets, bucket publishing (waits on Hammerwright's S3 target),
   the monitoring role, CI.

## Open

- **Source of truth once the panel exists.** Today every setting is a file
  in this repo. A panel on the server changes settings there. Leaning
  towards: the server keeps a site registry that both `make` and the panel
  write through the action layer, with an export back to the repo. To be
  settled in step 2.
- **What the panel is written in.** Leaning towards Rust with server-rendered
  pages and the same CSS as Hammerwright's admin, so the two feel related. To be
  settled in step 4.
- **Hardware changes from a panel on the same server.** cPanel and Plesk
  leave this to the host's console. Step 6 gives it a proper home; until
  then it stays `make plan` and `make apply`.
- **Licence** of Ingotyard itself.
- **Hammerwright side:** a `/healthz` route and a status page in its admin
  (version, pending migrations, publish queue, job failures).

## Borrowing from other panels

Concepts and layouts only (they are free to reuse under any licence), from
Coolify, Dokploy, Cockpit, HestiaCP and Plesk. No code is copied.
