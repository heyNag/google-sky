PREFIX ?= $(HOME)/.local/bin

.PHONY: check lint test install uninstall

check:
	bash -n cli/gsky
	bash -n infra/tailscale/startup.sh
	bash -n infra/tailscale/provision.sh
	bash -n infra/tailscale/provision-us-west1.sh
	bash -n infra/tailscale/provision-mumbai.sh
	bash -n infra/tailscale/provision-delhi.sh
	bash -n infra/dns/provision-zone.sh
	bash -n infra/backups/provision-bucket.sh
	bash -n infra/lab/colab-bucket.sh
	bash -n tests/test_gsky_status.sh
	bash -n tests/test_exit_node.sh
	bash -n tests/test_infra_modules.sh
	python3 -m json.tool infra/backups/lifecycle.json >/dev/null
	python3 -m py_compile platform/stop-billing/main.py

lint:
	shellcheck cli/gsky infra/tailscale/*.sh infra/dns/*.sh infra/backups/*.sh infra/lab/*.sh tests/*.sh

test: check
	bash tests/test_gsky_status.sh
	bash tests/test_exit_node.sh
	bash tests/test_infra_modules.sh

install:
	mkdir -p "$(PREFIX)"
	ln -sf "$(CURDIR)/cli/gsky" "$(PREFIX)/gsky"
	@echo "Linked $(PREFIX)/gsky -> $(CURDIR)/cli/gsky"

uninstall:
	rm -f "$(PREFIX)/gsky"
