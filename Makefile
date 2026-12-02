# Ingotyard: deploy the Hammerwright stack.
#
#   make help
#
# TARGET names an environment: `local`, `baremetal`, `testhost`, or a cloud
# environment under tofu/envs/ (`gcp-staging`, `gcp-prod`).
SHELL := /bin/bash
.DEFAULT_GOAL := help

TARGET ?= local
# The engine's source. A checkout made before the rename may still be in
# ../wrought: `make image HAMMERWRIGHT_SRC=../wrought`.
HAMMERWRIGHT_SRC ?= ../hammerwright
TOFU ?= tofu
CADDY_IMAGE ?= caddy:2.11.8-alpine
SITE_COMPOSE := docker compose -f compose/site.yml
EDGE_COMPOSE := docker compose -f compose/edge.yml
ANSIBLE_DIR := ansible
TOFU_DIR := tofu/envs/$(TARGET)

# The test host has its own throwaway age key; everything else uses yours.
ifeq ($(TARGET),testhost)
export SOPS_AGE_KEY_FILE := $(CURDIR)/.testhost/age.agekey
endif

# Where the inventory of a target lives.
ifeq ($(TARGET),local)
INVENTORY := inventories/local/hosts.yml
else ifeq ($(TARGET),baremetal)
INVENTORY := inventories/baremetal/hosts.yml
else ifeq ($(TARGET),testhost)
INVENTORY := inventories/testhost/hosts.yml
else
INVENTORY := inventories/generated/$(TARGET).yml
endif

PLAYBOOK = cd $(ANSIBLE_DIR) && ansible-playbook -i $(INVENTORY) -e ingotyard_env=$(TARGET) $(ANSIBLE_ARGS)
# SITE=<name> narrows an operation to one site.
SITE_ARG = $(if $(SITE),-e site_only=$(SITE))

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-z0-9-]+:.*##' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-18s %s\n", $$1, $$2}'

# --- Image ---------------------------------------------------------------
.PHONY: image
image: ## Build the Hammerwright image from HAMMERWRIGHT_SRC and save its archive
	scripts/image.sh $(HAMMERWRIGHT_SRC)

# --- Local Docker (no OpenTofu, no Ansible) --------------------------------
# Two Compose projects, as on a server: the site `local` (compose/site.yml)
# and the edge (compose/edge.yml), which serves it at https://localhost.
# `wrought` below is the engine's Compose service, named before the rename
# and kept (compose/site.yml).
.PHONY: up down logs seed admin
up: ## Local: start the site and the edge at https://localhost
	@docker image inspect hammerwright:dev >/dev/null 2>&1 || $(MAKE) image
	$(SITE_COMPOSE) up -d --wait
	$(EDGE_COMPOSE) up -d --wait
	scripts/edge-attach.sh
	@echo "Open https://localhost/ (Caddy's own certificate: accept it once)."
down: ## Local: stop the site and the edge (add V=1 to delete their data too)
	$(EDGE_COMPOSE) down $(if $(V),--volumes,)
	$(SITE_COMPOSE) down $(if $(V),--volumes,)
logs: ## Local: follow the logs of the site and the edge
	$(SITE_COMPOSE) logs -f --tail 50 & $(EDGE_COMPOSE) logs -f --tail 20; wait
seed: ## Local: load the starter site's demo content
	$(SITE_COMPOSE) exec wrought engine media add --site /site /site/media-samples/harbour-at-dusk.jpg --alt "A harbour at dusk"
	$(SITE_COMPOSE) exec wrought engine media add --site /site /site/media-samples/forge-yard.jpg --alt "A forge yard at sunset"
	$(SITE_COMPOSE) exec wrought engine content seed --site /site
admin: ## Local: create an administrator (EMAIL=you@example.org)
	@test -n "$(EMAIL)" || { echo "usage: make admin EMAIL=you@example.org"; exit 2; }
	$(SITE_COMPOSE) exec wrought engine user create --site /site --email $(EMAIL)

# --- Secrets -------------------------------------------------------------
.PHONY: age-key secrets edit-secrets
age-key: ## Create your age key (once per person)
	scripts/secrets.sh age-key
secrets: ## Create the secrets of TARGET: the shared file, or SITE's
	scripts/secrets.sh new $(TARGET) $(SITE)
edit-secrets: ## Edit the secrets of TARGET (the shared file, or SITE's)
	scripts/secrets.sh edit $(TARGET) $(SITE)

# --- Ansible -------------------------------------------------------------
.PHONY: collections configure upgrade backup restore rotate-secrets purge-site ping
collections: ## Install the Ansible collections into ansible/collections
	cd $(ANSIBLE_DIR) && ansible-galaxy collection install -r requirements.yml -p collections

$(ANSIBLE_DIR)/collections:
	$(MAKE) collections

build/image.yml:
	$(MAKE) image

configure: $(ANSIBLE_DIR)/collections build/image.yml ## Configure TARGET and every site (SITE=x: that site only)
	$(PLAYBOOK) playbooks/site.yml $(SITE_ARG)
upgrade: $(ANSIBLE_DIR)/collections build/image.yml ## Upgrade the sites of TARGET (or SITE) to their image, rolling back on failure
	$(PLAYBOOK) playbooks/upgrade.yml $(SITE_ARG)
backup: ## Take a backup of every site of TARGET now (or of SITE)
	$(PLAYBOOK) playbooks/backup.yml $(SITE_ARG)
restore: ## Restore SITE from a backup (CONFIRM=yes; FROM=other site, SNAPSHOT=id)
	@test -n "$(SITE)" || { echo "usage: make restore TARGET=x SITE=y CONFIRM=yes [FROM=z] [SNAPSHOT=id]"; exit 2; }
	$(PLAYBOOK) playbooks/restore.yml $(SITE_ARG) -e confirm_restore=$(if $(filter yes,$(CONFIRM)),true,false) \
		-e restore_from=$(FROM) -e restore_snapshot=$(SNAPSHOT)
rotate-secrets: ## Rotate the database password of SITE
	@test -n "$(SITE)" || { echo "usage: make rotate-secrets TARGET=x SITE=y"; exit 2; }
	scripts/secrets.sh rotate-db $(TARGET) $(SITE)
	$(PLAYBOOK) playbooks/rotate-secrets.yml $(SITE_ARG)
purge-site: ## Delete the set-aside data and the backups of a removed SITE (CONFIRM=yes)
	@test -n "$(SITE)" || { echo "usage: make purge-site TARGET=x SITE=y CONFIRM=yes"; exit 2; }
	$(PLAYBOOK) playbooks/purge-site.yml -e purge_site=$(SITE) -e confirm_purge=$(if $(filter yes,$(CONFIRM)),true,false)
ping: ## Check that Ansible reaches TARGET
	cd $(ANSIBLE_DIR) && ansible -i $(INVENTORY) all -m ansible.builtin.ping

# --- OpenTofu (cloud targets) ----------------------------------------------
.PHONY: init plan apply deploy destroy
init: ## Initialise OpenTofu for TARGET (needs backend.hcl)
	$(TOFU) -chdir=$(TOFU_DIR) init -backend-config=backend.hcl
plan: ## Show what OpenTofu would change for TARGET
	$(TOFU) -chdir=$(TOFU_DIR) plan -out=$(TARGET).tfplan
apply: ## Apply the plan saved by `make plan`
	$(TOFU) -chdir=$(TOFU_DIR) apply $(TARGET).tfplan
deploy: plan apply configure ## Build TARGET from nothing: plan, apply, configure
destroy: ## Destroy the infrastructure of TARGET (asks first)
	$(TOFU) -chdir=$(TOFU_DIR) destroy

# --- Test host and checks --------------------------------------------------
.PHONY: testhost-up testhost-down acceptance lint
testhost-up: ## Start a throwaway server in a container (then: make configure TARGET=testhost)
	scripts/testhost.sh up
	@for s in "" alpha beta; do \
		test -f ansible/secrets/testhost/$${s:-_shared}.sops.yml || $(MAKE) -s secrets TARGET=testhost SITE=$$s; \
	done
testhost-down: ## Remove the throwaway server and its data
	scripts/testhost.sh down
acceptance: $(ANSIBLE_DIR)/collections build/image.yml ## A fresh test host, every acceptance check, the host removed on success
	scripts/testhost.sh down
	$(MAKE) testhost-up
	test/acceptance.sh
	scripts/testhost.sh down
lint: ## ansible-lint, tofu fmt and validate, compose config
	cd $(ANSIBLE_DIR) && ansible-lint playbooks roles
	$(SITE_COMPOSE) config --quiet
	$(EDGE_COMPOSE) config --quiet
	@out=$$(docker run --rm -v $(CURDIR)/compose/Caddyfile:/c/Caddyfile:ro -v $(CURDIR)/compose/local:/c/sites:ro $(CADDY_IMAGE) \
		caddy validate --config /c/Caddyfile --adapter caddyfile 2>&1) || { echo "$$out"; exit 1; }; \
	echo "lint: Caddyfile: $$(echo "$$out" | grep -o 'Valid configuration')"
	@if command -v $(TOFU) >/dev/null; then $(TOFU) fmt -check -recursive tofu; \
	else echo "lint: $(TOFU) is not installed, skipping tofu fmt"; fi
