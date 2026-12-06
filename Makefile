.PHONY: deploy deploy-host deploy-cloud deploy-gaming deploy-container deploy-proxmox-host proxmox-host-check deploy-debian-gitlab debian-gitlab-check ci lint ansible-lint shellcheck fmt fmt-check edit-secrets updatekeys update-known-hosts reboot-all router-status reboot-router updates-status updates-guest updates-proxmox updates-gitlab updates-snapshots

# The host list comes from the flake (deploy.nodes). Evaluated only when used.
HOSTS = $(shell nix eval --raw .\#deploy.nodes --apply 'n: toString (builtins.attrNames n)')
CLOUD_HOSTS = $(filter xcloud-%,$(HOSTS))

# ---- CI: the only gates. Don't add more. ----
ci: fmt-check lint ansible-lint shellcheck

lint:
	nix flake check --all-systems --no-build

ansible-lint:
	./scripts/ansible-lint.sh

shellcheck:
	shellcheck -x --source-path=SCRIPTDIR scripts/*.sh

fmt:
	nix fmt

fmt-check:
	nix fmt -- --ci

# ---- NixOS deploys (run on root@proxmox, see docs/deployments.md) ----
deploy: lint
	@for host in $(HOSTS); do ./scripts/deploy-host.sh $$host; done

deploy-host:
	@test -n "$(HOST)" || { echo "Usage: make deploy-host HOST=<one of: $(HOSTS)>"; exit 1; }
	./scripts/deploy-host.sh $(HOST)

deploy-cloud:
	@for host in $(CLOUD_HOSTS); do ./scripts/deploy-host.sh $$host; done

deploy-gaming:
	./scripts/deploy-host.sh gaming

# The NixOS container on the Proxmox host. Run on root@proxmox.
deploy-container:
	./scripts/deploy-container.sh

# ---- Proxmox host (Ansible) ----
deploy-proxmox-host:
	cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml $(ANSIBLE_ARGS)

proxmox-host-check:
	cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml --check --diff $(ANSIBLE_ARGS)

# ---- GitLab guest, VM 110 (Ansible). Extra flags: ANSIBLE_ARGS="--tags gitlab" ----
DEBIAN_GUEST_DIR := collections/ansible_collections/fleet/debian_guest
DEBIAN_GUEST_PLAY = ANSIBLE_CONFIG=$(DEBIAN_GUEST_DIR)/ansible.cfg \
	ANSIBLE_COLLECTIONS_PATH=collections:$(HOME)/.ansible/collections \
	ansible-playbook -i $(DEBIAN_GUEST_DIR)/inventory/hosts.yml \
		$(DEBIAN_GUEST_DIR)/playbooks/site.yml

deploy-debian-gitlab:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-gitlab-debian $(ANSIBLE_ARGS)

debian-gitlab-check:
	$(DEBIAN_GUEST_PLAY) --limit proxmox-gitlab-debian --check --diff $(ANSIBLE_ARGS)

# ---- Secrets (secrets/<host>/secrets.yaml) ----
edit-secrets:
	@test -f "secrets/$(HOST)/secrets.yaml" || { echo "Usage: make edit-secrets HOST=<dir under secrets/>"; exit 1; }
	sops secrets/$(HOST)/secrets.yaml

updatekeys:
	@for f in secrets/*/secrets.yaml; do sops updatekeys --yes $$f; done

update-known-hosts:
	./scripts/update-known-hosts.sh

# ---- Operations ----
reboot-all:
	@for host in $(CLOUD_HOSTS); do ssh -o ConnectTimeout=3 root@$$host reboot || echo "Failed: $$host"; done

# Router: only when the operator asks (AGENTS.md).
router-status:
	./scripts/run-router-reboot.sh status

reboot-router:
	./scripts/run-router-reboot.sh reboot $(ROUTER_ARGS)

# Update windows: docs/runbooks/updates.md
updates-status:
	./scripts/updates-status.sh

updates-guest:
	@test -n "$(HOST)" || { echo "Usage: make updates-guest HOST=<guest>"; exit 1; }
	./scripts/updates-guest.sh $(HOST)

updates-proxmox:
	@test -n "$(CMD)" || { echo "Usage: make updates-proxmox CMD=<step>"; exit 1; }
	./scripts/updates-proxmox.sh $(CMD)

updates-gitlab:
	@test -n "$(VERSION)" || { echo "Usage: make updates-gitlab VERSION=<N.N.N-ce.0>"; exit 1; }
	./scripts/updates-gitlab.sh $(VERSION)

updates-snapshots:
	@test -n "$(CMD)" || { echo "Usage: make updates-snapshots CMD=list|prune"; exit 1; }
	./scripts/updates-snapshots.sh $(CMD)
