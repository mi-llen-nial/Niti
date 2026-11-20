SHELL := /bin/bash
UV := $(if $(wildcard .venv/bin/uv),$(CURDIR)/.venv/bin/uv,uv)
export UV_CACHE_DIR := $(CURDIR)/.runtime/uv-cache
export UV_PYTHON_INSTALL_DIR := $(CURDIR)/.tools/python
COMPOSE := docker compose -f compose.yaml -f compose.local.yaml --profile dev
SIMULATOR_ID ?= $(shell python3 scripts/choose-simulator.py)

.PHONY: bootstrap up down services logs sync api-test lint migrate seed smoke backup restore-check ios-generate ios-build ios-test
bootstrap:
	python3 scripts/bootstrap-dev.py
up: bootstrap
	$(COMPOSE) up -d --build
services: bootstrap
	$(COMPOSE) up -d db mailpit
down:
	$(COMPOSE) down
logs:
	$(COMPOSE) logs --tail=60 api worker
sync:
	$(UV) sync --project backend --all-extras
migrate:
	cd backend && $(UV) run python -m alembic upgrade head
api-test:
	cd backend && $(UV) run python -m pytest -q --tb=short
lint:
	cd backend && $(UV) run python -m ruff check app tests
seed:
	$(COMPOSE) exec api python -m app.seed
smoke:
	$(UV) run --project backend python scripts/smoke.py
backup:
	$(UV) run --project backend python scripts/backup-check.py
restore-check:
	$(UV) run --project backend python scripts/backup-check.py --verify-restore
ios-generate:
	python3 ios/generate_project.py
ios-build:
	xcodebuild -project ios/Niti.xcodeproj -scheme Niti -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
ios-test:
	xcodebuild -project ios/Niti.xcodeproj -scheme Niti -configuration Debug -destination 'platform=iOS Simulator,id=$(SIMULATOR_ID)' -derivedDataPath .runtime/DerivedData CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- test
