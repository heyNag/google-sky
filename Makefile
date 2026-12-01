PREFIX ?= $(HOME)/.local/bin

.PHONY: check test install uninstall

check:
	bash -n cli/gsky
	bash -n infra/tailscale/startup.sh
	bash -n infra/tailscale/provision.sh
	bash -n infra/tailscale/provision-us-west1.sh
	bash -n infra/tailscale/provision-mumbai.sh
	bash -n infra/tailscale/provision-delhi.sh
	bash -n tests/test_gsky_status.sh
	bash -n tests/test_exit_node.sh
	python3 -m py_compile platform/stop-billing/main.py

test: check
	bash tests/test_gsky_status.sh
	bash tests/test_exit_node.sh

install:
	mkdir -p "$(PREFIX)"
	ln -sf "$(CURDIR)/cli/gsky" "$(PREFIX)/gsky"
	@echo "Linked $(PREFIX)/gsky -> $(CURDIR)/cli/gsky"

uninstall:
	rm -f "$(PREFIX)/gsky"
