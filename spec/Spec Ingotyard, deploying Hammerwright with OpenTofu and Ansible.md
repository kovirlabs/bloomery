# Spec: Ingotyard, deploying Hammerwright with OpenTofu and Ansible

Ingotyard is the repo that deploys the Hammerwright stack to four targets: Google Cloud, AWS, bare metal and a local Docker host. OpenTofu creates the infrastructure, and Ansible configures every machine the same way, whatever it runs on. The application layer never knows which target it landed on.

## What gets deployed

The stack is the one in the Hammerwright spec: PostgreSQL, the Hammerwright binary, Caddy in front, a disk folder for published HTML, and storage for media.

| Part | Cloud (GCP / AWS) | Bare metal | Local Docker |
| --- | --- | --- | --- |
| Host | Compute Engine VM / EC2 instance | Your server, Debian or Ubuntu | Docker Engine on any machine |
| PostgreSQL | Self-run on the VM by default; Cloud SQL / RDS optional | Native package or container | Container |
| Hammerwright | Container or systemd service | Container or systemd service | Container |
| Caddy | Container or systemd service | Container or systemd service | Container |
| Published HTML | Persistent disk / EBS volume | Local disk | Named volume |
| Media | Disk by default; GCS / S3 optional | Local disk or MinIO | Named volume |
| DNS and TLS | Cloud DNS / Route 53 + Caddy ACME | Your DNS + Caddy ACME | Caddy internal certificate |

Design rules:

- **Single host first:** one VM runs everything. Publishing writes files to local disk, so one host is the natural unit; scale up before scaling out.
- **Managed Postgres is optional, not required:** Cloud SQL and RDS both support `LISTEN/NOTIFY`, so the publish listener works either way. Self-run Postgres keeps cost low and the targets identical.
- **Same images everywhere:** one Hammerwright container image from CI, pinned by digest, used on every target.
- **No lock-in:** nothing in the app layer depends on a cloud service; cloud extras sit behind variables you can switch off.
- **Open source tooling only:** OpenTofu (MPL-2.0, Linux Foundation) and Ansible (GPL-3.0).

## Division of labour

OpenTofu owns what exists; Ansible owns what runs on it.

| Concern | OpenTofu | Ansible |
| --- | --- | --- |
| Network, firewall, IPs | Yes | Host firewall only (nftables) |
| VMs, disks, buckets, managed DB | Yes | No |
| DNS records | Yes | No |
| OS packages, users, SSH, hardening | No | Yes |
| Docker or systemd services | No | Yes |
| Postgres config, roles, backups | Managed DB only | Self-run Postgres |
| Caddy, Hammerwright config, secrets on disk | No | Yes |
| Hand-off | Writes an inventory file and host variables | Reads them |

Bare metal and local Docker skip OpenTofu entirely and start at Ansible with a static inventory.

## Repository layout

```
ingotyard/
  tofu/
    modules/
      gcp-host/      # VPC, firewall, VM, disk, static IP
      aws-host/      # VPC, security group, EC2, EBS, Elastic IP
      gcp-extras/    # Cloud SQL, GCS bucket, Cloud DNS
      aws-extras/    # RDS, S3 bucket, Route 53
      inventory/     # renders Ansible inventory from outputs
    envs/
      gcp-prod/  aws-prod/  gcp-staging/
  ansible/
    inventories/
      generated/     # written by tofu
      baremetal/     # hand-written
      local/
    roles/
      common/ hardening/ docker/ postgres/ caddy/ hammerwright/ backups/ monitoring/
    playbooks/
      site.yml  upgrade.yml  backup.yml  restore.yml  rotate-secrets.yml
    group_vars/  host_vars/
  compose/
    compose.yml      # local Docker and container mode
  Makefile           # make plan / apply / configure / deploy TARGET=gcp-prod
```

## OpenTofu

- **Version:** OpenTofu 1.8 or later, providers pinned in `.terraform.lock.hcl`.
- **State:** remote backend per cloud (a GCS bucket for GCP, an S3 bucket with locking for AWS), with OpenTofu's client-side state encryption turned on so secrets in state are encrypted at rest.
- **Modules:** one host module per cloud with the same inputs and outputs, so environments look alike:
  - Inputs: `name`, `region`, `machine_size`, `disk_gb`, `ssh_keys`, `allowed_admin_cidrs`, `domain`, `use_managed_db`, `use_object_storage`.
  - Outputs: `public_ip`, `private_ip`, `ssh_user`, `db_endpoint` (when managed), `bucket` (when used).
- **Starting sizes:** about 2 vCPU and 4 GB RAM, with a 50 GB data disk kept separate from the boot disk so it survives a rebuild.
- **Firewall:** 80 and 443 open to the world; 22 only from `allowed_admin_cidrs` (or closed, using GCP IAP or AWS Session Manager instead).
- **Images:** latest Debian stable image from the provider, looked up by family, never hard-coded.
- **Inventory hand-off:** the `inventory` module writes `ansible/inventories/generated/<env>.yml` with the host, its IPs and variables such as `hammerwright_domain` and `db_mode`.
- **Safety:** `prevent_destroy` on the data disk, managed database and buckets.

## Option: publish to a storage bucket

Hammerwright can write published pages to an S3-compatible bucket instead of local disk, and a CDN serves the site from the bucket. The server then only handles editing, publishing and dynamic routes, and a static-only site needs no running server at all.

- **Engine setting:** `[publish] target = "disk"` (default) or `"s3"`, with `bucket`, `prefix`, `endpoint` and `region`. One S3 API covers AWS S3, Google Cloud Storage (S3 interoperability), Cloudflare R2, Backblaze B2 and MinIO.
- **Same publish flow:** NOTIFY → tag lookup → re-render → upload. Each object upload replaces the old one whole, so visitors see the old page or the new one, never half of it. Unpublishing deletes the object.
- **Paths:** pages are stored as `<path>/index.html`; the CDN maps `/articles/my-post/` to that key (a CloudFront Function on AWS; the bucket's main page setting on GCP).
- **Headers:** uploads set `Content-Type`, `Cache-Control` (short for HTML, about 60 s; long and immutable for fingerprinted CSS, JS and images) and an ETag.
- **Fresh content:** after each publish batch, Hammerwright invalidates only the changed paths at the CDN, so updates show within seconds. Check the provider's invalidation pricing; short HTML lifetimes alone are a cheaper fallback.
- **Dynamic routes:** the CDN sends `/admin/*`, `/api/*`, `/account/*`, `/preview/*` and search to the Hammerwright server as a second origin; everything else comes from the bucket.
- **Missing pages:** with bucket publishing there's no render-on-miss, so `engine build` pre-renders every publish route on first deploy and after template changes.
- **Access:** the bucket stays private; only the CDN reads it (Origin Access Control on AWS, a backend bucket on GCP). Hammerwright writes with a machine role or service account, never stored keys.
- **Media:** uploads and resized images go to the same bucket under `/media/`.

|  | AWS | GCP |
| --- | --- | --- |
| Bucket | S3, private | Cloud Storage, private |
| CDN | CloudFront with OAC | External HTTPS load balancer + Cloud CDN |
| TLS certificate | ACM (us-east-1 for CloudFront) | Google-managed certificate |
| Dynamic origin | EC2 instance behind the same distribution | VM in a backend service behind the same load balancer |
| OpenTofu module | `aws-bucket-site` | `gcp-bucket-site` |

Ansible changes are small: the `hammerwright` role writes the bucket settings and the `caddy` role is only needed for dynamic routes or can be skipped. Local and bare metal can use the same option with MinIO.

## Ansible

One playbook, `site.yml`, configures any target. The variable `runtime` picks how services run: `container` (Docker Compose) or `native` (systemd).

| Role | Does |
| --- | --- |
| `common` | Timezone, packages, admin users, SSH keys, unattended security updates |
| `hardening` | SSH without passwords or root login, nftables firewall, fail2ban, audit logging |
| `docker` | Docker Engine and Compose plugin from Docker's repo (container runtime only) |
| `postgres` | Self-run Postgres: install, tuning by RAM, roles, `pg_hba`, WAL archiving; skipped when `db_mode: managed` |
| `caddy` | Caddyfile with `try_files` to the publish folder, fall-through to Hammerwright, ACME or internal TLS |
| `hammerwright` | Pulls the image or binary by version, writes `site.toml` and env file, runs migrations, starts the service |
| `backups` | Nightly `pg_dump` and media sync to restic (local, S3, GCS or B2), with retention and a restore check |
| `monitoring` | node\_exporter, postgres\_exporter, Caddy metrics; optional Wazuh agent |

Rules:

- **Idempotent:** running `site.yml` twice changes nothing the second time; CI checks this with Molecule.
- **Same roles everywhere:** cloud, bare metal and local differ only in inventory variables.
- **Ordering:** Postgres, then migrations, then Hammerwright, then Caddy, so traffic never reaches an app without its schema.
- **Upgrades:** `upgrade.yml` takes a backup, pulls the new version, runs migrations, restarts Hammerwright, checks `/healthz`, and rolls back to the previous image if it fails.

## Bare metal

- Start from a minimal Debian or Ubuntu install with SSH and your key.
- Write `ansible/inventories/baremetal/hosts.yml` by hand: host, `runtime`, `hammerwright_domain`, `db_mode: local`.
- Run `make configure TARGET=baremetal`.
- Fits your Proxmox VMs as well as physical servers.

## Local Docker

- `compose/compose.yml` defines `postgres`, `hammerwright` and `caddy`, with named volumes for data, published HTML and media.
- `docker compose up` gives a working site at `https://localhost` with Caddy's internal certificate; no OpenTofu or Ansible needed.
- The same file is what the `container` runtime installs on servers, with production values from Ansible, so local matches production.
- A `compose.dev.yml` override mounts templates and content from your working folder for live editing.

## Secrets

- **Source of truth:** SOPS-encrypted files in the repo, using age keys; Ansible decrypts them at run time.
- **What's secret:** database password, session signing key, SMTP credentials, backup repository key, API tokens.
- **On the host:** written to a root-owned env file read only by the Hammerwright service, never into the image.
- **Cloud option:** pull from Secret Manager (GCP) or Secrets Manager (AWS) instead, by switching a variable.
- **Rotation:** `rotate-secrets.yml` generates new values, updates the database role and restarts the services.

## CI and environments

- On every change: `tofu fmt` and `tofu validate`, `ansible-lint`, Molecule tests against a container, and `tofu plan` posted to the pull request.
- Applying stays manual for production: someone approves the plan before `tofu apply` and `site.yml` run.
- Environments: `local`, `staging` (smallest cloud size) and `prod`, each with its own state and inventory.

## Phased plan

1. **Local:** Compose file and the `hammerwright`, `caddy` and `postgres` roles.
   - [ ] `docker compose up` serves a page and publishes an edit to disk
2. **Bare metal:** full role set on a Proxmox VM with static inventory.
   - [ ] A fresh VM goes from blank to serving in one `make configure`
3. **GCP:** `gcp-host` module, inventory hand-off, DNS and TLS.
   - [ ] `make deploy TARGET=gcp-staging` builds the whole stack from nothing
4. **AWS:** `aws-host` module with the same inputs and outputs.
   - [ ] The same Ansible run works on AWS with no role changes
5. **Hardening:** backups with restore test, upgrade rollback, monitoring, managed DB and object storage options.
   - [ ] Restore from backup into a new environment in under 30 minutes

## Open questions

- **Default runtime:** containers everywhere, or native systemd on servers for a lighter footprint?
- **Backup destination:** a cloud bucket, a Backblaze B2 bucket, or your own storage?
- **Secrets:** SOPS with age, or Ansible Vault, which you may already use?
- **Which cloud first:** GCP or AWS for the first public trial?
- **Packaging:** ship this as part of the Hammerwright repo, or as a separate `ingotyard` repo the community can fork?
