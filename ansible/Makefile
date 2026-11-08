.PHONY: help check apply deploy lint vault-edit ssh upgrade reboot

INVENTORY = inventory/proxmox.ini
PLAYBOOK = proxmox.yml

help:
	@echo "Proxmox Ansible Playbook Management"
	@echo ""
	@echo "Usage:"
	@echo "  make check        - Run ansible-playbook in dry-run mode (--check)"
	@echo "  make apply        - Run ansible-playbook to apply configurations (deploy)"
	@echo "  make deploy       - Alias for 'make apply'"
	@echo "  make lint         - Run ansible-lint against the playbook and roles"
	@echo "  make vault-edit   - Edit the encrypted Vault file (group_vars/all/vault.yml)"
	@echo "  make ssh          - Connect to the Proxmox host via SSH"
	@echo "  make upgrade      - Disabled; use 'make updates-proxmox CMD=upgrade' from the repo root"
	@echo "  make reboot       - Disabled; use 'make updates-proxmox CMD=reboot CONFIRM=yes' from the repo root"
	@echo ""

check:
	ansible-playbook -i $(INVENTORY) $(PLAYBOOK) --check --diff

apply:
	ansible-playbook -i $(INVENTORY) $(PLAYBOOK) --diff

deploy: apply

lint:
	cd .. && ./scripts/ansible-lint.sh


vault-edit:
	ansible-vault edit group_vars/all/vault.yml

ssh:
	ssh root@proxmox

# Refused on purpose. An ad-hoc dist-upgrade skips the snapshots and the DKMS
# gate; an ad-hoc reboot skips the guest shutdown order. Use the gated steps
# (docs/runbooks/updates.md).
upgrade reboot:
	@echo "ERROR: 'make $@' is disabled. Use the gated steps from the repo root:" >&2
	@echo "  make updates-proxmox CMD=snapshot | upgrade | dkms-gate" >&2
	@echo "  make updates-proxmox CMD=shutdown-guests | shutdown-truenas | reboot CONFIRM=yes" >&2
	@echo "See docs/runbooks/updates.md (Quarterly hypervisor window)." >&2
	@exit 1
