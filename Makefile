# Local build entry for opencode-android.
#
# Full native builds run in CI (.github/workflows/build-daily.yml, Linux
# x86_64 + Zig + NDK + Rust + Bun); this Makefile reproduces every stage that
# runs locally: tests, lint, vendor checks, and packaging from a prebuilt
# CLI binary. See "Building from source" in README.md.
#
#   make help
#   make test [TEST=install]
#   make lint
#   make check-vendor
#   make vendors [VENDORS=all|libopentui|pty] [FORCE=0|1]
#   make package UPSTREAM_TAG=v2.0.24 [WORKSPACE=...] [WORK=...] [OUT=...] [SUFFIX=2]
#   make package-native NATIVE_VERSION=0.1.0-preview.6.dev.268ed10d90 NATIVE_SERVER_VERSION=2.6.4 [OPENTUI_VERSION=0.9.18] [VERSION_SUFFIX=1]
#   make apt-repo [REPO_DIR=apt-repo] [OUT=out] [SIGN=1] [KEEP=4]
#   make clean

TEST ?=
UPSTREAM_TAG ?=
NATIVE_VERSION ?=
NATIVE_SERVER_VERSION ?=
OPENTUI_VERSION ?= 0.9.18
VENDORS ?= all
FORCE ?= 0
WORKSPACE ?= $(CURDIR)
WORK ?= $(CURDIR)/work
OUT ?= $(CURDIR)/out
SUFFIX ?= 1
APT_REPO_DIR ?= $(CURDIR)/apt-repo
SIGN ?= 1
KEEP ?= 4

.PHONY: help test lint check-vendor vendors package package-native apt-repo clean

help:
	@echo "Targets:"
	@echo "  test          run the bats suite (TEST=<suite> for one suite)"
	@echo "  lint          shellcheck scripts + actionlint workflows (if installed)"
	@echo "  check-vendor  manifest checksums + ELF gates for present vendor natives"
	@echo "  vendors       verify/stage vendor cache (VENDORS=..., FORCE=1 rebuilds)"
	@echo "  package       build zip/deb/pacman from a prebuilt CLI (needs UPSTREAM_TAG)"
	@echo "  package-native build zip/deb/pacman for the Rust TUI"
	@echo "                needs scripts/build-native.sh outputs (out/native/opencode-native,"
	@echo "                out/opentui-<ver>/libopentui.so; OPENTUI_VERSION default 0.9.18)"
	@echo "                plus NATIVE_VERSION and NATIVE_SERVER_VERSION"
	@echo "  apt-repo      build signed APT repo from OUT/*.deb (SIGN=0 skips gpg)"
	@echo "  clean         remove work/, out/, upstream/, dist/ (generated dirs)"

test:
	bash tests/run.sh $(TEST)

lint:
	shellcheck -S warning -x install.sh scripts/*.sh tests/*.sh
	if command -v actionlint >/dev/null 2>&1; then actionlint; else echo "actionlint not installed, skipping workflow lint"; fi

check-vendor:
	bash tests/run.sh vendor

vendors:
	VENDORS="$(VENDORS)" FORCE="$(FORCE)" WORKSPACE="$(WORKSPACE)" WORK="$(WORK)" OUT="$(OUT)" bash scripts/build-vendors.sh

package:
	@if [ -z "$(UPSTREAM_TAG)" ]; then echo "usage: make package UPSTREAM_TAG=v2.0.24" >&2; exit 1; fi
	UPSTREAM_TAG="$(UPSTREAM_TAG)" VERSION_SUFFIX="$(SUFFIX)" WORKSPACE="$(WORKSPACE)" WORK="$(WORK)" OUT="$(OUT)" bash scripts/package.sh

package-native:
	@if [ -z "$(NATIVE_VERSION)" ] || [ -z "$(NATIVE_SERVER_VERSION)" ]; then echo "usage: make package-native NATIVE_VERSION=0.1.0-preview.6.dev.268ed10d90 NATIVE_SERVER_VERSION=2.6.4 [OPENTUI_VERSION=0.9.18] [VERSION_SUFFIX=1]" >&2; exit 1; fi
	NATIVE_VERSION="$(NATIVE_VERSION)" NATIVE_SERVER_VERSION="$(NATIVE_SERVER_VERSION)" OPENTUI_VERSION="$(OPENTUI_VERSION)" VERSION_SUFFIX="$(or $(VERSION_SUFFIX),$(SUFFIX))" WORKSPACE="$(WORKSPACE)" WORK="$(WORK)" OUT="$(OUT)" bash scripts/package-native.sh

apt-repo:
	bash scripts/apt-repo.sh --repo "$(APT_REPO_DIR)" --keep "$(KEEP)" \
		$(if $(filter 0,$(SIGN)),--no-sign) --key-file apt/opencode-android.gpg \
		$(OUT)/*.deb

clean:
	rm -rf work out upstream dist apt-repo
