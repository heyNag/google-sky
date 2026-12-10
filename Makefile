PREFIX ?= $(HOME)/.local/bin
ZSH_COMPLETION_DIR ?= $(if $(wildcard /opt/homebrew/share/zsh/site-functions/.),/opt/homebrew/share/zsh/site-functions,$(HOME)/.local/share/zsh/site-functions)

.PHONY: check lint test install uninstall

check:
	bash -n config.env.example
	bash -n cli/gsky
	bash -n infra/tailscale/startup.sh
	bash -n infra/tailscale/provision.sh
	bash -n infra/dns/provision-zone.sh
	bash -n infra/backups/provision-bucket.sh
	bash -n infra/lab/colab-bucket.sh
	bash -n tests/test_gsky_status.sh
	bash -n tests/test_gsky_doctor.sh
	bash -n tests/test_exit_node.sh
	bash -n tests/test_infra_modules.sh
	python3 -m json.tool infra/backups/lifecycle.json >/dev/null
	python3 -B -c "import pathlib; p = pathlib.Path('platform/stop-billing/main.py'); compile(p.read_text(), str(p), 'exec')"
	python3 -B -c "import pathlib; p = pathlib.Path('tests/test_stop_billing.py'); compile(p.read_text(), str(p), 'exec')"

lint:
	shellcheck cli/gsky infra/tailscale/*.sh infra/dns/*.sh infra/backups/*.sh infra/lab/*.sh tests/*.sh

test: check
	bash tests/test_gsky_status.sh
	bash tests/test_gsky_doctor.sh
	bash tests/test_exit_node.sh
	bash tests/test_infra_modules.sh
	python3 -B -m unittest discover -s tests -p 'test_*.py' -v

install:
	mkdir -p "$(PREFIX)"
	ln -sf "$(CURDIR)/cli/gsky" "$(PREFIX)/gsky"
	@echo "Linked $(PREFIX)/gsky -> $(CURDIR)/cli/gsky"
	@if mkdir -p "$(ZSH_COMPLETION_DIR)" 2>/dev/null && ./cli/gsky completion zsh > "$(ZSH_COMPLETION_DIR)/_gsky" 2>/dev/null; then \
		echo "Installed Zsh completion -> $(ZSH_COMPLETION_DIR)/_gsky"; \
	else \
		echo "Skipped Zsh completion install (set ZSH_COMPLETION_DIR or run: gsky completion zsh)"; \
	fi

uninstall:
	rm -f "$(PREFIX)/gsky" "$(ZSH_COMPLETION_DIR)/_gsky"
