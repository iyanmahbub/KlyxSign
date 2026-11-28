.PHONY: verify

# Preparation is only reproducible if it leaves a clean checkout unchanged.
verify:
	@if [ -n "$$(git status --porcelain)" ]; then echo 'verify requires a clean working tree'; git status --short; exit 1; fi
	python3 Tools/klyx-arch-check.py
	python3 Tools/klyx-vault-vector.py
	python3 Tools/test-bootstrap.py
	python3 Tools/render-icon.py --check
	./Tools/klyx-prepare.sh
	@if [ -n "$$(git status --porcelain)" ]; then echo 'prepare changed the working tree'; git status --short; exit 1; fi
