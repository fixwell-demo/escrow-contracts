# Uses a local Foundry install when there is one, otherwise the pinned Docker image.
FOUNDRY_VERSION := v1.11.0
FOUNDRY_IMAGE   := ghcr.io/foundry-rs/foundry:$(FOUNDRY_VERSION)

ifneq ($(shell command -v forge 2>/dev/null),)
run = $(1)
else
# The image's entrypoint is `sh -c`, so the command is passed as one string.
# The named volume keeps the downloaded compiler between runs.
run = docker run --rm -v "$(CURDIR)":/work -w /work \
	-v fixwell-foundry-home:/home/foundry \
	-e FOUNDRY_PROFILE $(FOUNDRY_IMAGE) "$(1)"
endif

.PHONY: check fmt fmt-check build test

## check: everything CI runs (format check, build, tests)
check: fmt-check build test

fmt:
	$(call run,forge fmt)

fmt-check:
	$(call run,forge fmt --check)

build:
	$(call run,forge build --sizes)

test:
	$(call run,forge test -vvv)
