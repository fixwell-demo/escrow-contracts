# Uses a local Foundry install when there is one, otherwise the pinned Docker image.
FOUNDRY_VERSION := v1.11.0
FOUNDRY_IMAGE   := ghcr.io/foundry-rs/foundry:$(FOUNDRY_VERSION)

ifneq ($(shell command -v forge 2>/dev/null),)
run = $(1)
else
# The image's entrypoint is `sh -c`, so the command is passed as one string.
# The named volume keeps the downloaded compiler between runs.
# A second argument, when given, is extra options for `docker run`.
run = docker run --rm $(2) -v "$(CURDIR)":/work -w /work \
	-v fixwell-foundry-home:/home/foundry \
	-e FOUNDRY_PROFILE $(FOUNDRY_IMAGE) "$(1)"
endif

# Fuzz and invariant tests are left out of the snapshot: their gas varies with the random inputs.
SNAPSHOT_FLAGS := --no-match-test '^(testFuzz|invariant)'
# `forge snapshot --check` passes with a line left over from a test that no longer exists, so a
# fresh snapshot is compared with the committed one as a whole.
SNAPSHOT_FRESH := cache/gas-snapshot.fresh

.PHONY: check fmt fmt-check build test snapshot snapshot-check smoke deploy-sepolia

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
smoke:
	$(call run,sh script/smoke-anvil.sh)

## deploy-sepolia: deploy to the Sepolia testnet and verify the source; needs a filled-in .env
# With Docker the variables go in with --env-file, so no secret is on a command line. A local
# Foundry gets them from the script, which reads .env the same way.
deploy-sepolia:
	@test -f .env || { echo "deploy-sepolia: .env is missing: copy .env.example to .env and fill it in" >&2; exit 1; }
	$(call run,sh script/deploy-sepolia.sh,--env-file .env)
