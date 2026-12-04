.PHONY: test lint

test:
	/bin/bash tests/run-tests.sh

lint:
	/bin/bash -n hermes-cleanup.sh
