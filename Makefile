# Uses a local Foundry install when there is one, otherwise the pinned Docker image.
FOUNDRY_VERSION := v1.11.0
FOUNDRY_IMAGE   := ghcr.io/foundry-rs/foundry:$(FOUNDRY_VERSION)

ifneq ($(shell command -v forge 2>/dev/null),)
run = $(1)
else
# The image's entrypoint is `sh -c`, so the command is passed as one string.
# The named volume keeps the downloaded compiler between runs.
# --init: without it the shell is PID 1, which ignores Ctrl-C and `docker stop`. With it the
# signal goes to that shell alone, which waits for the command it is running, so the init
# process is told to signal the whole group, as a terminal does.
run = docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 -v "$(CURDIR)":/work -w /work \
	-v fixwell-foundry-home:/home/foundry \
	-e FOUNDRY_PROFILE $(FOUNDRY_IMAGE) "$(1)"
endif

# Fuzz and invariant tests are left out of the snapshot: their gas varies with the random inputs.
SNAPSHOT_FLAGS := --no-match-test '^(testFuzz|invariant)'
# `forge snapshot --check` passes with a line left over from a test that no longer exists, so a
# fresh snapshot is compared with the committed one as a whole.
SNAPSHOT_FRESH := cache/gas-snapshot.fresh

.PHONY: check fmt fmt-check build test snapshot snapshot-check smoke deploy-sepolia resume-sepolia verify-sepolia \
	web-check web-e2e demo demo-down deploy-check

## check: format check, build, tests, gas snapshot
check: fmt-check build test snapshot-check

fmt:
	$(call run,forge fmt)

fmt-check:
	$(call run,forge fmt --check)

build:
	$(call run,forge build --sizes)

test:
	$(call run,forge test -vvv)

## snapshot: rewrite .gas-snapshot after an intended gas change
snapshot:
	$(call run,forge snapshot $(SNAPSHOT_FLAGS))

## snapshot-check: fail on any difference from .gas-snapshot
snapshot-check:
	$(call run,mkdir -p cache && forge snapshot $(SNAPSHOT_FLAGS) --snap $(SNAPSHOT_FRESH) && diff -u .gas-snapshot $(SNAPSHOT_FRESH))

## smoke: deploy to a local Anvil node and walk the release, dispute and refund paths
# exec: the script is then the process that Docker waits for, so on Ctrl-C the container
# stays up until the script has stopped Anvil and removed its files.
smoke:
	$(call run,exec sh script/smoke-anvil.sh)

# The Sepolia targets need a filled-in .env. The script reads it itself, the same way with
# a local Foundry and in Docker, so no secret is on a command line.

## deploy-sepolia: deploy to the Sepolia testnet, record the addresses, verify the source
deploy-sepolia:
	$(call run,sh script/deploy-sepolia.sh deploy)

## resume-sepolia: finish an interrupted Sepolia broadcast, then record and verify
resume-sepolia:
	$(call run,sh script/deploy-sepolia.sh resume)

## verify-sepolia: verify the source of the recorded Sepolia contracts; safe to run again
verify-sepolia:
	$(call run,sh script/deploy-sepolia.sh verify)

# The front end in web/ runs on the local Node (22). Its ABI check and its end-to-end tests
# read the Foundry artifacts in out/, so both targets build the contracts first.

# npm writes this file at the end of an install, so it is newer than the lockfile it was
# installed from until the lockfile changes.
WEB_DEPS := web/node_modules/.package-lock.json

$(WEB_DEPS): web/package-lock.json
	cd web && npm ci

## web-check: front end lint, typecheck, unit tests, ABI check and build
web-check: build $(WEB_DEPS)
	cd web && npm run check

## web-e2e: front end Playwright tests on a throwaway Anvil node, at desktop and phone width
web-e2e: build $(WEB_DEPS)
	cd web && npx playwright install chromium && npm run test:e2e

## demo: the whole demo in Docker: local chain, seeded escrows, the page at http://127.0.0.1:8080
demo:
	docker compose up --build

## demo-down: stop the demo and remove its containers and volumes
demo-down:
	docker compose down -v

# The policy is the server's own deploy script, fetched from the infra repository: it is
# what refuses a file at deploy time. Needs curl, bash, jq and Docker Compose 5 or later.
DEPLOY_CHECKER_URL := https://raw.githubusercontent.com/fixwell-demo/infra/main/ansible/roles/deploy/files/fixwell-deploy
DEPLOY_CHECKER     := cache/fixwell-deploy

## deploy-check: check deploy/compose.yml against the server's policy, as a deploy would
deploy-check:
	mkdir -p cache
	curl --fail --silent --show-error --location --output $(DEPLOY_CHECKER) $(DEPLOY_CHECKER_URL)
	bash $(DEPLOY_CHECKER) --check escrow-contracts chain.fixwelldemo.com < deploy/compose.yml
