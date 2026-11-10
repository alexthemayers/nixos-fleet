.PHONY: deploy deploy-host deploy-cloud deploy-proxmox-host proxmox-host-check deploy-debian-guest debian-guest-check deploy-debian-gitlab debian-gitlab-check deploy-debian-observability debian-observability-check deploy-debian-dev debian-dev-check deploy-gaming lint ansible-lint check-inventory check-prometheus-rules check-obs-config check-dashboard-jobs check-secrets check-secrets-keys check-jellyfin-xml shellcheck test-router-reboot test-updates-scripts test-postgres-collation-metric test-vikunja-pool test-truenas-zpool-metrics test-grow-root test-iperf-coordinator test-nix-common test-check-live-promql test-obs-tailscale-env test-apps-image-pull test-unit-memory-throttle test-check-dashboard-jobs test-check-alert-rules test-check-prometheus-scrapes test-check-docs-links test-makefile check-docs-links check-vector-config test-check-vector-config check-ansible-downloads test-check-ansible-downloads test-check-ansible-module-args ci check-live-promql print-hosts print-deploy-paused fmt fmt-check edit-secrets updatekeys update-known-hosts reboot-all router-status reboot-router bench-jellyfin-io jellyfin-library-audit media-optimize test-media-optimize changed-hosts updates-status updates-guest updates-proxmox updates-gitlab updates-snapshots

# Single source of truth for the fleet inventory used by the operator targets.
# Keep in sync with config/fleet-inventory.nix; scripts/check-inventory.sh
# compares the two and CI fails when they drift.
# DEPLOY_PAUSED hosts stay in PROD_HOSTS (inventory) and are not activated.
CLOUD_HOSTS   := xcloud-caddy xcloud-postgres
GAMING_HOSTS  := gaming
DEPLOY_PAUSED :=

PROD_HOSTS := $(CLOUD_HOSTS) $(GAMING_HOSTS)

# Production activation is: build on this machine, nix-copy the
# closure, switch. Paused hosts are skipped.
define deploy_hosts
	@for host in $(1); do \
		case " $(DEPLOY_PAUSED) " in \
			*" $$host "*) echo "Skipping $$host (deploy paused)"; continue ;; \
		esac; \
		./scripts/deploy-host.sh $$host; \
	done
endef

deploy: lint
	$(call deploy_hosts,$(PROD_HOSTS))

deploy-host:
	@if [ -z "$(HOST)" ]; then \
		echo "ERROR: HOST is not set. Usage: make deploy-host HOST=<hostname>"; \
		echo "Known hosts: $(PROD_HOSTS)"; \
		exit 1; \
	fi
	./scripts/deploy-host.sh $(HOST)

deploy-proxmox-host:
	cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml

proxmox-host-check:
	cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml --check --diff

# Debian guests (VM 109 apps, VM 110 GitLab). Not the hypervisor playbook.
# site.yml refuses to run without --limit. Extra flags: ANSIBLE_ARGS="--tags jellyfin".
# PROXMOX_ANSIBLE_HOST overrides the hypervisor name when it does not resolve.
DEBIAN_GUEST_DIR := collections/ansible_collections/fleet/debian_guest
DEBIAN_GUEST_PLAY = ANSIBLE_CONFIG=$(DEBIAN_GUEST_DIR)/ansible.cfg \
	ANSIBLE_COLLECTIONS_PATH=collections:$(HOME)/.ansible/collections \
	ansible-playbook -i $(DEBIAN_GUEST_DIR)/inventory/hosts.yml \
		$(DEBIAN_GUEST_DIR)/playbooks/site.yml

deploy-debian-guest:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-applications-debian $(ANSIBLE_ARGS)

debian-guest-check:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-applications-debian --check --diff $(ANSIBLE_ARGS)

# VM 110. Omnibus GitLab on Debian.
deploy-debian-gitlab:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-gitlab-debian $(ANSIBLE_ARGS)

debian-gitlab-check:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-gitlab-debian --check --diff $(ANSIBLE_ARGS)

# VM 111. MagicDNS hostname proxmox-observability-debian.
deploy-debian-observability:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-observability-debian $(ANSIBLE_ARGS)

debian-observability-check:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-observability-debian --check --diff $(ANSIBLE_ARGS)

# VM 112. MagicDNS stays proxmox-dev.
deploy-debian-dev:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-dev-debian $(ANSIBLE_ARGS)

debian-dev-check:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-dev-debian --check --diff $(ANSIBLE_ARGS)

deploy-cloud:
	$(call deploy_hosts,$(CLOUD_HOSTS))

deploy-gaming:
	./scripts/deploy-host.sh gaming

lint:
	./scripts/lint.sh

# Full local gate matching GitLab `test` (except jellyfin-io-bench build).
ci: lint fmt-check check-inventory ansible-lint check-jellyfin-xml shellcheck check-obs-config check-secrets-keys test-router-reboot test-updates-scripts test-media-optimize test-postgres-collation-metric test-vikunja-pool test-truenas-zpool-metrics test-grow-root test-iperf-coordinator test-nix-common test-check-live-promql test-obs-tailscale-env test-apps-image-pull test-unit-memory-throttle test-check-dashboard-jobs test-check-alert-rules test-check-prometheus-scrapes test-check-docs-links test-makefile check-docs-links check-vector-config test-check-vector-config check-ansible-downloads test-check-ansible-downloads test-check-ansible-module-args

# Offline ansible-lint for ansible/ and fleet.debian_guest. Not folded into
# make lint (Nix flake check stays Nix-only).
ansible-lint:
	./scripts/ansible-lint.sh

check-inventory:
	./scripts/check-inventory.sh

check-jellyfin-xml:
	./scripts/check-jellyfin-xml.sh

shellcheck:
	./scripts/shellcheck.sh

# Hygiene + promtool for the committed Prometheus alert rules.
# Hygiene runs on Darwin; promtool needs x86_64 (CI / proxmox-dev).
check-prometheus-rules:
	./scripts/check-prometheus-rules.sh

# promtool + amtool on committed observability YAML. In GitLab CI.
check-obs-config:
	./scripts/check-obs-config.sh

# Dashboard/rules PromQL job= and host= vs scrapes/inventory. Needs nix eval
# unless HOSTS_JSON is set. In CI via check-obs-config.
check-dashboard-jobs:
	@hosts_json=$$(mktemp); \
	trap 'rm -f "$$hosts_json"' EXIT; \
	if [ -n "$${HOSTS_JSON:-}" ]; then cp "$$HOSTS_JSON" "$$hosts_json"; \
	else nix eval --json \
	  '.#nixosConfigurations.xcloud-caddy.config.fleet.inventory.hosts' \
	  >"$$hosts_json"; fi; \
	python3 ./scripts/check-dashboard-jobs.py "$$hosts_json"

# Requires the operator age key. Not run in CI.
check-secrets:
	./scripts/check-secrets.sh

# Required secret key *names* without decrypt. In GitLab + GitHub CI.
check-secrets-keys:
	python3 ./scripts/check-secrets-keys.py

# Pure helpers in router-reboot.py (no live router).
test-router-reboot:
	python3 ./scripts/test_router_reboot.py

# scripts/updates-*.sh against fake ssh/make/ansible-playbook shims on PATH:
# refusal paths only, no live host.
test-updates-scripts:
	python3 ./scripts/test_updates_scripts.py

# postgres-collation-metric.sh with a fake psql: a failing query publishes nothing.
test-postgres-collation-metric:
	python3 ./scripts/test_postgres_collation_metric.py

# The Tailscale exporter env file must reach `podman --env-file` unquoted.
test-obs-tailscale-env:
	python3 ./scripts/test_obs_tailscale_env.py

# Podman units pull their pinned image outside the unit's MemoryHigh.
test-apps-image-pull:
	python3 ./scripts/test_apps_image_pull.py

# unit-memory-throttle.sh publishes per-unit memory.high events for UnitMemoryThrottled.
test-unit-memory-throttle:
	python3 ./scripts/test_unit_memory_throttle.py

# check-live-promql.py logic (no live Prometheus): substitution, rule parity, errors.
test-check-live-promql:
	python3 ./scripts/test_check_live_promql.py

# nix_bin must fail with a message when Nix is missing, not exit silently.
test-nix-common:
	python3 ./scripts/test_nix_common.py

# The iperf3 coordinator caps cross-site pairs at 120M and takes an explicit binary path.
test-iperf-coordinator:
	python3 ./scripts/test_iperf_coordinator.py

# grow-root.sh must refuse a non-ext4 or non-last-partition root before it changes anything.
test-grow-root:
	python3 ./scripts/test_grow_root.py

# truenas-zpool-metrics.py must fail closed: no pool series when the query fails.
test-truenas-zpool-metrics:
	python3 ./scripts/test_truenas_zpool_metrics.py

# Vikunja's maxopenconnections must not exceed its PgBouncer session pool_size.
test-vikunja-pool:
	python3 ./scripts/test_vikunja_pool.py

# Pure helpers in check-dashboard-jobs.py (no flake eval).
test-check-dashboard-jobs:
	python3 ./scripts/test_check_dashboard_jobs.py

test-check-alert-rules:
	python3 ./scripts/test_check_alert_rules.py

test-check-prometheus-scrapes:
	python3 ./scripts/test_check_prometheus_scrapes.py

test-check-docs-links:
	python3 ./scripts/test_check_docs_links.py

# Makefile structure: ci prerequisites exist, .PHONY is complete, every
# scripts/test_*.py suite and scripts/check-* checker is reached by ci.
test-makefile:
	python3 ./scripts/test_makefile.py

# Render every Vector config (NixOS, Debian guests, Proxmox host), fail on
# drift from config/vector/, then `vector validate`. Needs `vector` (ci-tools
# on Linux). Darwin: ALLOW_NO_VECTOR=1 make check-vector-config.
check-vector-config:
	python3 ./scripts/check-vector-config.py

test-check-vector-config:
	python3 ./scripts/test_check_vector_config.py

# Every Ansible get_url has a checksum, no apt signed_by URL, no apt_key,
# every Galaxy collection is version-pinned
# (docs/adr/2026-11-06-pin-ansible-downloads.md).
check-ansible-downloads:
	python3 ./scripts/check-ansible-downloads.py

test-check-ansible-downloads:
	python3 ./scripts/test_check_ansible_downloads.py

# Module-argument validity needs ansible-doc and the Galaxy collections, so
# the checker itself runs inside scripts/ansible-lint.sh (make ansible-lint).
test-check-ansible-module-args:
	python3 ./scripts/test_check_ansible_module_args.py

# Relative markdown links, scripts/* refs and `make <target>` refs outside
# ADRs.
check-docs-links:
	python3 ./scripts/check-docs-links.py

# Live Prometheus sample. Manual / scheduled only; allow_failure in CI.
check-live-promql:
	./scripts/check-live-promql.sh

# Consumed by scripts/check-inventory.sh.
print-hosts:
	@echo $(PROD_HOSTS)

print-deploy-paused:
	@echo $(DEPLOY_PAUSED)

# Hosts whose toplevel outPath differs from BEFORE (default origin/main).
BEFORE ?= origin/main
changed-hosts:
	./scripts/changed-hosts.sh $(BEFORE)

# 4K Jellyfin I/O bench (transcode + Direct Play). Builds x86_64-linux Go on
# proxmox-dev, runs on proxmox-applications-debian.
# Override: HOST=... DURATION=120s BENCH_CMD=directplay
BENCH_CMD ?= all
bench-jellyfin-io:
	./scripts/run-jellyfin-io-bench.sh $(BENCH_CMD)

# Read-only media-share audit on proxmox-applications-debian (NFO ids,
# multi-movie folders, nested season packs, rarsets, AppleDouble).
# Override: HOST= MEDIA=
jellyfin-library-audit:
	./scripts/jellyfin-library-audit.sh

# Encode one Movies/Shows file on proxmox-applications-debian.
# FILE is the path on that host. CHECK=1 only prints the decision.
# SECONDS=20 encodes a clip and does not replace. DRY_RUN=1 encodes
# the whole file and does not replace. Override: HOST=
media-optimize:
	test -n "$(FILE)"
	./scripts/media-optimize-encode.sh $(if $(CHECK),--check,) $(if $(SECONDS),--seconds $(SECONDS),) $(if $(DRY_RUN),--dry-run,) --file "$(FILE)"

test-media-optimize:
	python3 scripts/test_media_optimize_plan.py

fmt:
	nix fmt

fmt-check:
	nix fmt -- --ci 

# Per-host secret files live at secrets/<hostname>/secrets.yaml.
# NixOS: host flake name. Ansible guests: inventory MagicDNS name
# (e.g. HOST=proxmox-applications-debian). See docs/adr/2026-11-06-ansible-guest-secrets.md.
edit-secrets:
	@if [ -z "$(HOST)" ]; then \
		echo "ERROR: HOST is not set. Usage: make edit-secrets HOST=<hostname>"; \
		echo "Known hosts: $(PROD_HOSTS)"; \
		exit 1; \
	fi
	@if [ ! -f secrets/$(HOST)/secrets.yaml ]; then \
		echo "ERROR: secrets/$(HOST)/secrets.yaml does not exist."; \
		exit 1; \
	fi
	sops secrets/$(HOST)/secrets.yaml

update-known-hosts:
	./scripts/update-known-hosts.sh

# Rekey every host file after changing recipients in .sops.yaml.
updatekeys:
	@for host in $(PROD_HOSTS); do \
		if [ -f secrets/$$host/secrets.yaml ]; then \
			echo "Updating keys for $$host..."; \
			sops updatekeys --yes secrets/$$host/secrets.yaml; \
		fi; \
	done

# Router (192.168.3.1) web admin from proxmox-dev. router-status logs in and
# prints Tailscale paths, no reboot. reboot-router reboots it; refuses
# 01:30-05:30 unless ROUTER_ARGS=--force. Only when the operator asks
# (.cursor/rules/router-reboot.mdc, docs/runbooks/router-reboot.md).
router-status:
	./scripts/run-router-reboot.sh status

reboot-router:
	./scripts/run-router-reboot.sh reboot $(ROUTER_ARGS)

# gaming is the usual deploy builder and a desktop; do not reboot it with the
# fleet.
reboot-all:
	@for host in $(CLOUD_HOSTS); do \
		echo "Rebooting $$host..."; \
		ssh -o ConnectTimeout=3 root@$$host "reboot" || echo "Failed to reboot $$host"; \
	done

# Update windows (docs/runbooks/updates.md). Live SSH from the operator
# machine, so not part of `ci`; test-updates-scripts covers the refusal paths.
# Pending updates on the hypervisor and the four Debian guests.
updates-status:
	./scripts/updates-status.sh

# Monthly apt window for one guest, e.g. make updates-guest HOST=proxmox-dev.
updates-guest:
	@if [ -z "$(HOST)" ]; then \
		echo "ERROR: HOST is not set. Usage: make updates-guest HOST=<guest>"; \
		echo "Order: proxmox-applications-debian proxmox-gitlab-debian proxmox-dev proxmox-observability-debian"; \
		exit 1; \
	fi
	./scripts/updates-guest.sh $(HOST)

# Quarterly hypervisor window, one step per CMD: check snapshot upgrade
# dkms-gate shutdown-guests shutdown-truenas reboot start-guests verify.
# shutdown-*, reboot need CONFIRM=yes. Full outage of about 12 minutes.
updates-proxmox:
	@if [ -z "$(CMD)" ]; then \
		echo "ERROR: CMD is not set. Usage: make updates-proxmox CMD=<step>"; \
		exit 1; \
	fi
	./scripts/updates-proxmox.sh $(CMD)

# One gitlab-ce stop, e.g. make updates-gitlab VERSION=19.2.10-ce.0
# BACKUPS_CONFIRMED=yes. The version must already be in host_vars.
updates-gitlab:
	@if [ -z "$(VERSION)" ]; then \
		echo "ERROR: VERSION is not set. Usage: make updates-gitlab VERSION=<N.N.N-ce.0>"; \
		exit 1; \
	fi
	./scripts/updates-gitlab.sh $(VERSION)

# pre-update-* snapshots on VMs 100 and 109-112: CMD=list or CMD=prune
# (older than 7 days; nothing else is touched).
updates-snapshots:
	@if [ -z "$(CMD)" ]; then \
		echo "ERROR: CMD is not set. Usage: make updates-snapshots CMD=list|prune"; \
		exit 1; \
	fi
	./scripts/updates-snapshots.sh $(CMD)
