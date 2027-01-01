# JS-SoC: re-run the published checks. Needs Linux, bash, git, python3 and Docker.
.PHONY: help reproduce sim layout equiv-routed equiv-rtl clean
.DEFAULT_GOAL := help

help: ## Show this list
	@grep -E '^[a-z-]+:.*## ' Makefile | sed -E 's/:.*## /|/' | awk -F'|' '{printf "  make %-14s %s\n", $$1, $$2}'

reproduce: ## Simulations, then checksum, density, antenna and DRC of the final GDS
	bash verification/reproduce.sh all

sim: ## RTL and synthesized netlist simulations only
	bash verification/reproduce.sh sim

layout: ## Checks of the final GDS only
	bash verification/reproduce.sh layout

equiv-routed: ## Formal equivalence of the synthesized and routed netlists (slow)
	bash verification/reproduce.sh equiv-routed

equiv-rtl: ## Formal equivalence of RTL and synthesized netlist (not completed by us)
	bash verification/reproduce.sh equiv-rtl

clean: ## Delete build/
	rm -rf build
