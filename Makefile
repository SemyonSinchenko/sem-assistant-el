# Server rollout: `git pull && make rollout`. Details: dev/rollout.py.
PYTHON ?= python3
ROLLOUT = $(PYTHON) dev/rollout.py

.PHONY: rollout rollout-dry rollback status orgnote-sync test test-python lint

rollout:  ## Build, test in the new image, restart changed services, verify
	$(ROLLOUT) rollout $(ARGS)

rollout-dry:  ## Print what rollout would run
	$(ROLLOUT) rollout --dry-run $(ARGS)

rollback:  ## Put the previous emacs image back into service
	$(ROLLOUT) rollback

status:  ## Deployed vs checked-out commit, container status
	$(ROLLOUT) status

orgnote-sync:  ## Run the orgnote sync cycle now (git pre-pull + orgnote-cli) and wait
	$(ROLLOUT) orgnote-sync

test:  ## Full ERT suite (local, needs eask)
	eask test ert app/elisp/tests/sem-test-runner.el

test-python:  ## pytest for the sem-arxiv CLI (needs uv)
	cd app/python/sem-arxiv && uv run --group dev pytest -q

lint:  ## Unmatched delimiters in all elisp sources
	sh dev/elisplint.sh app/elisp/*.el app/elisp/tests/*.el
