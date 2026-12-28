# Entry points for local runs and CI. Each job of .github/workflows/ci.yml
# runs one of these targets, so a local `make <job>` runs what CI runs.
#
# Tools come from PATH; CI installs the versions pinned in ci.yml. Targets
# whose inputs a later change adds print a `skip:` line and pass until those
# files exist.
#
# `make image` pushes to $(REGISTRY), because the license check reads the
# SBOM from a registry. Locally: docker run -d -p 5000:5000 registry:2

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.ONESHELL:
.DELETE_ON_ERROR:
MAKEFLAGS += --no-builtin-rules

CHART := chart/agent-mooring
PLATFORM ?= linux/amd64
REGISTRY ?= localhost:5000
AGENT_IMAGE ?= $(REGISTRY)/agent-mooring:ci
TLS_IMAGE ?= $(REGISTRY)/agent-mooring-tls-proxy:ci
TEST_IMAGE ?= agent-mooring-test:ci
E2E_AGENT_IMAGE ?= agent-mooring:e2e
E2E_TLS_IMAGE ?= agent-mooring-tls-proxy:e2e
# CI sets the pinned values; these defaults are for local runs.
CRDS_CATALOG_REF ?= main
GOVULNCHECK_VERSION ?= latest
MERMAID_CLI_VERSION ?= latest
CRDS_SCHEMA := https://raw.githubusercontent.com/datreeio/CRDs-catalog/$(CRDS_CATALOG_REF)/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json

.PHONY: all lint unit modules chart go image e2e docs release-dry-run sandbox-audit

all: lint unit modules chart go

# Shell files are found by extension (.sh, .bash, .bats), by a shell or bats
# shebang, or by a `# shellcheck shell=` first line (profile.d snippets).
lint:
	@mapfile -t files < <(
	  git ls-files --cached --others --exclude-standard | while IFS= read -r f; do
	    [ -f "$$f" ] || continue
	    case "$$f" in
	      *.sh | *.bash | *.bats) echo "$$f" ;;
	      *.md | *.yaml | *.yml | *.json | *.toml) ;;
	      *) head -n 1 "$$f" | grep -qE '^#!.*[/ ](ba|da|k)?sh([[:space:]]|$$)|^#!.*[/ ]bats([[:space:]]|$$)|^# shellcheck shell=' && echo "$$f" || true ;;
	    esac
	  done | sort
	)
	if [ "$${#files[@]}" -eq 0 ]; then
	  echo "skip: no shell files"
	else
	  echo "shellcheck and shfmt: $${#files[@]} files"
	  shellcheck "$${files[@]}"
	  shfmt -d "$${files[@]}"
	fi
	echo "hadolint: Dockerfile"
	hadolint Dockerfile
	mapfile -t docs < <(git ls-files --cached --others --exclude-standard -- 'docs/*.md' | sort)
	mapfile -t diagrams < <(
	  for f in "$${docs[@]}"; do
	    [ -f "$$f" ] && grep -q '^ *```mermaid' "$$f" && echo "$$f"
	  done || true
	)
	if [ "$${#diagrams[@]}" -eq 0 ]; then
	  echo "skip: no mermaid blocks found in docs/"
	  exit 0
	fi
	tmp="$$(mktemp -d)"
	trap 'rm -rf "$$tmp"' EXIT
	# Chrome's sandbox needs user namespaces, which CI runners restrict.
	echo '{"args": ["--no-sandbox"]}' >"$$tmp/puppeteer.json"
	export PUPPETEER_CACHE_DIR="$$tmp/cache"
	npm install --silent --no-audit --no-fund --prefix "$$tmp" "@mermaid-js/mermaid-cli@$(MERMAID_CLI_VERSION)"
	# npm may block the postinstall script that downloads the browser.
	"$$tmp/node_modules/.bin/puppeteer" browsers install chrome-headless-shell >/dev/null
	for f in "$${diagrams[@]}"; do
	  echo "mermaid: $$f"
	  out="$$tmp/out/$${f//\//_}"
	  mkdir -p "$$out"
	  "$$tmp/node_modules/.bin/mmdc" --quiet -p "$$tmp/puppeteer.json" -i "$$f" -o "$$out/out.md"
	done

# Needs the npm registry; not part of `all`. The sandbox-audit workflow runs it
# on pull requests that touch the sandbox and weekly.
sandbox-audit:
	scripts/check-sandbox-audit.sh

unit:
	@if [ ! -d tests/unit ]; then
	  echo "skip: tests/unit does not exist"
	  exit 0
	fi
	bats --recursive tests/unit

modules:
	@if [ ! -f scripts/check-modules.sh ]; then
	  echo "skip: scripts/check-modules.sh does not exist"
	  exit 0
	fi
	scripts/check-modules.sh
	scripts/check-modules.sh --docs
	if [ -n "$$(git status --porcelain -- docs/modules.md tools/README.md)" ]; then
	  git --no-pager diff -- docs/modules.md tools/README.md
	  echo "the module tables are out of date: run make docs" >&2
	  exit 1
	fi

# Every values file in ci/ and examples/ is linted and rendered, and the
# output validated against the Kubernetes schemas and, for CRDs (Gateway API,
# cert-manager, External Secrets, Cilium), the CRDs catalog.
chart:
	@mapfile -t values < <(ls $(CHART)/ci/*.yaml examples/*.yaml 2>/dev/null || true)
	if [ "$${#values[@]}" -eq 0 ]; then
	  echo "helm lint: default values"
	  helm lint --strict $(CHART)
	fi
	for f in "$${values[@]}"; do
	  echo "helm lint and kubeconform: $$f"
	  helm lint --strict $(CHART) -f "$$f"
	  helm template mooring $(CHART) -n agent-mooring -f "$$f" \
	    | kubeconform -strict -summary \
	        -schema-location default \
	        -schema-location '$(CRDS_SCHEMA)'
	done
	if helm template mooring $(CHART) --set session=Bad_Name >/dev/null 2>&1; then
	  echo "an invalid session name rendered" >&2
	  exit 1
	fi
	if [ -d $(CHART)/tests ]; then
	  helm unittest $(CHART)
	  # The fragment checks (two harnesses, env conflict) need extra module
	  # fragments. .helmignore hides tests/ from the chart's files, so they
	  # run on a copy with the fixtures placed in modules/.
	  if [ -f $(CHART)/tests/fixtures/fragments_test.yaml ]; then
	    tmp="$$(mktemp -d)"
	    trap 'rm -rf "$$tmp"' EXIT
	    cp -R $(CHART) "$$tmp/chart"
	    cp "$$tmp"/chart/tests/fixtures/second-harness.yaml "$$tmp"/chart/tests/fixtures/env-conflict.yaml "$$tmp/chart/modules/"
	    helm unittest --skip-schema-validation -f 'tests/fixtures/*_test.yaml' "$$tmp/chart"
	  fi
	else
	  echo "skip: $(CHART)/tests does not exist"
	fi
	if [ -f $(CHART)/README.md.gotmpl ]; then
	  $(MAKE) --no-print-directory docs-values
	  if [ -n "$$(git status --porcelain -- docs/values.md)" ]; then
	    git --no-pager diff -- docs/values.md
	    echo "docs/values.md is out of date: run make docs" >&2
	    exit 1
	  fi
	else
	  echo "skip: $(CHART)/README.md.gotmpl does not exist"
	fi

go:
	@if [ ! -f go.mod ]; then
	  echo "skip: go.mod does not exist"
	  exit 0
	fi
	unformatted="$$(gofmt -l .)"
	if [ -n "$$unformatted" ]; then
	  gofmt -d .
	  exit 1
	fi
	go vet ./...
	go test -race ./...
	# Reports only the vulnerabilities the code can reach. CI pins the version.
	go run golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION) ./...

# The public image and the tls-proxy image go to $(REGISTRY) with an SBOM;
# the test image (Claude Code, OpenCode and Rex baked in) is only loaded locally. The
# verify stage's file system is exported and scanned: a fixable CRITICAL fails.
image:
	@has_stage() { grep -qiE "^FROM[[:space:]].*[[:space:]]AS[[:space:]]+$$1[[:space:]]*$$" Dockerfile; }
	# The test and verify stages fetch the Claude Code version the chart pins,
	# so a Renovate bump of it is checked here.
	cc_version="$$(sed -n '/^  claude-code:/,/^  [a-z]/s/^    version: *"\{0,1\}\([^"]*\)"\{0,1\} *$$/\1/p' $(CHART)/values.yaml | head -n 1)"
	echo "Claude Code version for test and verify: $${cc_version:-image default}"
	docker buildx build --platform $(PLATFORM) --sbom=true --push -t $(AGENT_IMAGE) .
	docker buildx build --platform $(PLATFORM) --push --target tls-proxy -t $(TLS_IMAGE) .
	docker pull -q $(AGENT_IMAGE)
	docker pull -q $(TLS_IMAGE)
	# The tls-proxy image ships to users too: a fixable CRITICAL fails here.
	trivy image --scanners vuln --severity CRITICAL --ignore-unfixed --exit-code 1 $(TLS_IMAGE)
	if has_stage test; then
	  docker buildx build --platform $(PLATFORM) --load --target test --build-arg CLAUDE_CODE_VERSION="$$cc_version" -t $(TEST_IMAGE) .
	else
	  echo "skip: no test stage in the Dockerfile"
	fi
	if has_stage verify; then
	  rm -rf dist/verify
	  docker buildx build --platform $(PLATFORM) --target verify --build-arg CLAUDE_CODE_VERSION="$$cc_version" --output type=local,dest=dist/verify .
	  trivy rootfs --scanners vuln --severity CRITICAL --ignore-unfixed --exit-code 1 dist/verify
	else
	  echo "skip: no verify stage in the Dockerfile"
	fi
	if [ -f tests/image/run.sh ]; then
	  tests/image/run.sh $(AGENT_IMAGE) $(TEST_IMAGE)
	else
	  echo "skip: tests/image/run.sh does not exist"
	fi
	if [ -f scripts/check-licenses.sh ]; then
	  scripts/check-licenses.sh $(AGENT_IMAGE)
	else
	  echo "skip: scripts/check-licenses.sh does not exist"
	fi

e2e:
	@if [ ! -f tests/e2e/kind.sh ]; then
	  echo "skip: tests/e2e/kind.sh does not exist"
	  exit 0
	fi
	docker buildx build --platform $(PLATFORM) --load -t $(E2E_AGENT_IMAGE) .
	docker buildx build --platform $(PLATFORM) --load --target tls-proxy -t $(E2E_TLS_IMAGE) .
	tests/e2e/kind.sh $(E2E_AGENT_IMAGE) $(E2E_TLS_IMAGE)

# Regenerates the generated documentation: docs/values.md from the chart and
# the module tables in docs/modules.md and tools/README.md.
docs: docs-values
	@if [ -f scripts/check-modules.sh ]; then
	  scripts/check-modules.sh --docs
	else
	  echo "skip: scripts/check-modules.sh does not exist"
	fi

.PHONY: docs-values
docs-values:
	@if [ ! -f $(CHART)/README.md.gotmpl ]; then
	  echo "skip: $(CHART)/README.md.gotmpl does not exist"
	  exit 0
	fi
	helm-docs --chart-search-root $(CHART) --template-files README.md.gotmpl --output-file ../../docs/values.md

# What a push to main would release from this checkout: the version and the
# notes. Needs the tags (git fetch --tags).
release-dry-run:
	@out="$$(scripts/release/next-version.sh push)"
	echo "$$out"
	version="$$(sed -n 's/^version=//p' <<<"$$out")"
	if [ "$$version" = skip ]; then
	  echo "no shipped path changed since the last release"
	  exit 0
	fi
	git-cliff --unreleased --tag "$$version" --strip all
