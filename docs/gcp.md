# Trying Ingotyard on Google Cloud

This walks through `gcp-staging` from an empty Google Cloud project to a
server running a site with a real certificate, and back to nothing. You run every command
that touches your Google account; nothing here needs a domain.

## What it costs

`gcp-staging` creates one `e2-small` VM (2 shared vCPU, 2 GB), a 20 GB boot
disk, a 20 GB data disk and one static IP address. At list prices that is
roughly 50 to 70 US cents a day, about $17 to $20 a month if left running;
check the [pricing calculator](https://cloud.google.com/products/calculator)
for your region. The state bucket costs a fraction of a cent. `make destroy`
removes everything except that bucket. New accounts usually get free trial
credit that covers this many times over.

## 1. Install the two tools

Ingotyard needs OpenTofu and the Google Cloud CLI on your machine. Both have
Debian/Ubuntu packages:

- OpenTofu: <https://opentofu.org/docs/intro/install/deb/>
- gcloud: <https://cloud.google.com/sdk/docs/install#deb>

```sh
tofu version      # 1.8 or later
gcloud version
```

## 2. Sign in and pick a project

```sh
gcloud auth login                         # your browser opens
gcloud auth application-default login     # credentials OpenTofu uses

# A new project keeps the trial separate and easy to delete.
PROJECT=ingotyard-trial-$RANDOM           # project IDs are global; any free one
gcloud projects create $PROJECT
gcloud config set project $PROJECT

# Link billing (the project cannot create a VM without it).
gcloud billing accounts list
gcloud billing projects link $PROJECT --billing-account=XXXXXX-XXXXXX-XXXXXX

gcloud services enable compute.googleapis.com
```

## 3. Create the state bucket

OpenTofu keeps its state in a bucket, encrypted on your machine before it
is uploaded.

```sh
gcloud storage buckets create gs://$PROJECT-ingotyard-state \
  --location=us-central1 --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update gs://$PROJECT-ingotyard-state --versioning

cd tofu/envs/gcp-staging
echo "bucket = \"$PROJECT-ingotyard-state\"" > backend.hcl
```

Choose the passphrase that encrypts the state and keep it somewhere safe
(a password manager). Without it the state cannot be read.

```sh
export TF_VAR_state_passphrase='a long passphrase, 16+ characters'
```

## 4. Describe the environment

Still in `tofu/envs/gcp-staging`:

```sh
cat > terraform.tfvars <<EOF
project             = "$PROJECT"
region              = "us-central1"
ssh_keys            = ["$(cat ~/.ssh/id_ed25519.pub)"]
allowed_admin_cidrs = ["$(curl -s https://api.ipify.org)/32"]
acme_email          = "you@example.org"
EOF
cd ../../..
```

- `allowed_admin_cidrs` is your current public address: only it can reach
  SSH. If your address changes, update it and run `make plan apply` again.
- `acme_email` is the contact for the Let's Encrypt account. Leave it out
  for Caddy's own certificate (the browser will warn).
- With no `sites`, the server runs one site, `main`, made from the starter
  site in `site/`, at `https://main.<ip>.sslip.io/`. sslip.io is a free
  public DNS service that answers any `<anything>.<ip>.sslip.io` name with
  that IP, so Caddy can get a real certificate without you owning a domain.
  To run more sites, or your own, add a `sites` map (see
  `terraform.tfvars.example`); a site without `domains` gets
  `<name>.<ip>.sslip.io`.

## 5. Secrets and the image

```sh
make age-key                                 # once: your key for the secrets files
make secrets TARGET=gcp-staging              # ansible/secrets/gcp-staging/_shared.sops.yml (backup key)
make secrets TARGET=gcp-staging SITE=main    # ansible/secrets/gcp-staging/main.sops.yml, one per site
make image                                   # builds Hammerwright from ../hammerwright
```

## 6. Deploy

```sh
make init   TARGET=gcp-staging
make plan   TARGET=gcp-staging    # read it: 9 resources to add
make apply  TARGET=gcp-staging    # about a minute
```

`apply` prints the address and writes
`ansible/inventories/generated/gcp-staging.yml`. Give the VM half a minute
to boot, accept its host key, then configure it:

```sh
ssh bloomery@<public_ip> true     # answer yes once
make configure TARGET=gcp-staging # about five minutes on a new VM
```

(`make deploy TARGET=gcp-staging` is `plan`, `apply` and `configure` in one
go; use it once the host key is known.)

## 7. Look at it

```sh
tofu -chdir=tofu/envs/gcp-staging output urls
```

Open that address. To sign in to the admin, create an account and load the
demo content (each site is a Compose project in `/opt/bloomery/sites/<name>`):

```sh
ssh bloomery@<public_ip>
cd /opt/bloomery/sites/main
sudo docker compose exec wrought engine media add --site /site /site/media-samples/harbour-at-dusk.jpg --alt "A harbour at dusk"
sudo docker compose exec wrought engine media add --site /site /site/media-samples/forge-yard.jpg --alt "A forge yard at sunset"
sudo docker compose exec wrought engine content seed --site /site
sudo docker compose exec wrought engine user create --site /site --email you@example.org
```

`user create` prints a one-time link to choose a password. Then edit an
article at `/admin/` and watch the public page change: that is the publish
flow running on the VM's data disk.

Things worth trying while it is up:

```sh
make backup  TARGET=gcp-staging                         # dump + media to restic, with a restore check
make restore TARGET=gcp-staging SITE=main CONFIRM=yes   # put the latest backup back
make configure TARGET=gcp-staging                       # again: it should change nothing
make image && make upgrade TARGET=gcp-staging           # after a change in ../hammerwright
```

A second site is one more entry in `sites`, `make secrets ... SITE=<name>`,
`make apply` (it rewrites the inventory) and `make configure`.

## 8. Tear it down

```sh
make destroy TARGET=gcp-staging
```

Staging sets `protect_data = false`, so the data disk goes too. To remove
every trace, delete the project (this also deletes the state bucket):

```sh
gcloud projects delete $PROJECT
```

## Going to production

`gcp-prod` is the same code with an `e2-medium`, a 50 GB data disk and
`protect_data = true`: OpenTofu then refuses to destroy the data disk, and
a rebuilt VM picks the same disk up again. Point a DNS `A` record for each
site's domains at the address `apply` prints and set the sites' `domains`
in `terraform.tfvars`. Send backups somewhere other than the data disk: set
`restic_repository` to a bucket (see the README).
