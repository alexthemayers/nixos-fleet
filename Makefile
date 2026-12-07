.PHONY: deploy deploy-host deploy-cloud deploy-gaming deploy-container deploy-proxmox-host proxmox-host-check ci lint ansible-lint shellcheck fmt fmt-check edit-secrets updatekeys update-known-hosts reboot-all router-status reboot-router updates-status updates-proxmox update-gitlab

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

# Outside a git checkout (the rsync deploy copy) treefmt walked /nix/store
# and rewrote files there (2026-12-07).
GIT_CHECKOUT = @git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "run this in a git checkout, not the deploy copy"; exit 1; }

fmt:
	$(GIT_CHECKOUT)
	nix fmt

fmt-check:
	$(GIT_CHECKOUT)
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

updates-proxmox:
	@test -n "$(CMD)" || { echo "Usage: make updates-proxmox CMD=<step>"; exit 1; }
	./scripts/updates-proxmox.sh $(CMD)

# Bump packages/gitlab to a GitLab release (VERSION=X.Y.Z, default latest).
# Runs on the x86 builder and copies the result back.
update-gitlab:
	rsync -az --delete --exclude='.git/' --exclude='result' --exclude='.direnv/' ./ root@proxmox:/root/nixos-fleet-gitlab/
	ssh root@proxmox 'cd /root/nixos-fleet-gitlab && PATH=/nix/var/nix/profiles/default/bin:$$PATH nix develop .#gitlab-update -c python3 scripts/update-gitlab.py $(or $(VERSION),latest)'
	rsync -az --delete root@proxmox:/root/nixos-fleet-gitlab/packages/gitlab/ packages/gitlab/

