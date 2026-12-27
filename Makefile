APP_DIR      := app
SCHEME       := AssKickApp
DESTINATION  := platform=macOS
DERIVED_DATA := .build/DerivedData
LOG_SUBSYSTEM ?= com.galyuk.asskick.app
ARGS ?= --last 30m
ASSETS  := app/Sources/Assets.xcassets
ICONSET := $(ASSETS)/AppIcon.appiconset
CERT_NAME  ?= AssKick Local Code Signing
KEYCHAIN   ?= $(HOME)/Library/Keychains/login.keychain-db
CONFIG     ?= Debug
APP_BUNDLE ?= $(APP_DIR)/$(DERIVED_DATA)/Build/Products/$(CONFIG)/AssKick.app
DEBUG_APP_BUNDLE   := $(APP_DIR)/$(DERIVED_DATA)/Build/Products/Debug/AssKick.app
RELEASE_APP_BUNDLE := $(APP_DIR)/$(DERIVED_DATA)/Build/Products/Release/AssKick.app
PROD_DB_PATH       ?= $(HOME)/Library/Application Support/AssKick/asskick.db
DEV_DB_PATH        ?= $(HOME)/Library/Application Support/AssKick/asskick-dev.db
BACKUP_DIR         ?= $(HOME)/Library/Application Support/AssKick/Backups
.DEFAULT_GOAL := help

.PHONY: help gen build release test run open clean icons logs logs-stream creds-set creds-status cert sign verify-sign

help:
	@echo "Доступные таргеты:"
	@echo "  make build    — обновить .xcodeproj и собрать Debug-версию"
	@echo "  make run      — собрать и запустить свежее .app"
	@echo "  make open     — запустить новейшее .app (при pending-миграциях или DEV=1 запускает DEV-копию БД)"
	@echo "  make test     — прогнать юнит-тесты"
	@echo "  make release  — собрать и подписать Release, сделать бэкап, применить pending-миграции и запустить"
	@echo "  make gen      — перегенерировать .xcodeproj через xcodegen"
	@echo "  make clean    — удалить артефакты сборки (DerivedData)"
	@echo "  make icons    — сгенерировать иконки для приложения"
	@echo "  make logs     — показать логи (например: ARGS=\"--last 5m\" CAT=AppLog)"
	@echo "  make logs-stream — следить за логами в реальном времени (опционально CAT=AppLog)"
	@echo "  make creds-set — интерактивно добавить или обновить учётные данные Coral Club"
	@echo "  make creds-status — проверить наличие учётных данных Coral Club"

gen:
	cd $(APP_DIR) && xcodegen generate

build: gen
	cd $(APP_DIR) && xcodebuild build \
		-scheme $(SCHEME) \
		-configuration Debug \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)
	$(MAKE) sign CONFIG=Debug

release: gen
	cd $(APP_DIR) && xcodebuild build \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)
	$(MAKE) sign APP_BUNDLE="$(RELEASE_APP_BUNDLE)"
	$(MAKE) verify-sign APP_BUNDLE="$(RELEASE_APP_BUNDLE)"
	@set -eu; \
	APP="$(RELEASE_APP_BUNDLE)"; \
	EXEC=$$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$$APP/Contents/Info.plist" 2>/dev/null || true); \
	if [ -n "$$EXEC" ] && pgrep -x "$$EXEC" >/dev/null 2>&1; then \
		echo "Closing running $$EXEC..."; \
		pkill -x "$$EXEC" 2>/dev/null || true; \
		sleep 1; \
	fi; \
	PENDING_LIST=$$(python3 -c 'import pathlib, re; p = pathlib.Path("migrations/pending"); files = sorted(p.glob("*.sql"), key=lambda f: (int(m.group(1)) if (m := re.fullmatch(r"v(\d+)(?:_.*)?", f.stem)) else 10**9, f.name)) if p.is_dir() else []; print("\n".join(str(f) for f in files))'); \
	if [ -n "$$PENDING_LIST" ]; then \
		if [ -f "$(PROD_DB_PATH)" ]; then \
			mkdir -p "$(BACKUP_DIR)"; \
			TS=$$(date +"%Y-%m-%d_%H%M%S"); \
			BACKUP_FILE="$(BACKUP_DIR)/asskick-$${TS}-pre-release.sqlite"; \
			ESCAPED_BACKUP=$$(python3 -c 'import sys; print(sys.argv[1].replace("\\", "\\\\").replace("\"", "\\\""))' "$$BACKUP_FILE"); \
			echo "Backing up production DB to $$BACKUP_FILE..."; \
			sqlite3 "$(PROD_DB_PATH)" ".backup \"$${ESCAPED_BACKUP}\""; \
			CHECK=$$(sqlite3 "$$BACKUP_FILE" "PRAGMA quick_check;"); \
			if [ "$$CHECK" != "ok" ]; then \
				echo "ERROR: Pre-release backup quick_check failed: $$CHECK"; \
				exit 1; \
			fi; \
			echo "Pre-release backup verified (quick_check: ok)."; \
			printf '%s\n' "$$PENDING_LIST" | while IFS= read -r script; do \
				[ -z "$$script" ] && continue; \
				echo "Applying migration: $$script"; \
				sqlite3 -bail "$(PROD_DB_PATH)" < "$$script"; \
			done; \
			mkdir -p migrations/done; \
			printf '%s\n' "$$PENDING_LIST" | while IFS= read -r script; do \
				[ -z "$$script" ] && continue; \
				mv "$$script" "migrations/done/"; \
				echo "Archived migration to migrations/done/$$(basename "$$script")"; \
			done; \
		else \
			echo "Production DB not found at $(PROD_DB_PATH); leaving migrations/pending/ untouched (fresh bootstrap on launch)."; \
		fi; \
	fi; \
	echo "Launching $$APP"; \
	open "$$APP"

test: gen
	cd $(APP_DIR) && xcodebuild test \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)

open:
	@set -eu; \
	DEBUG_APP="$(DEBUG_APP_BUNDLE)"; \
	RELEASE_APP="$(RELEASE_APP_BUNDLE)"; \
	APP=""; \
	BEST_MTIME=0; \
	for candidate in "$$DEBUG_APP" "$$RELEASE_APP"; do \
		BIN="$$candidate/Contents/MacOS/AssKick"; \
		if [ -f "$$BIN" ]; then \
			MTIME=$$(stat -f %m "$$BIN"); \
			if [ "$$MTIME" -ge "$$BEST_MTIME" ]; then \
				BEST_MTIME="$$MTIME"; \
				APP="$$candidate"; \
			fi; \
		fi; \
	done; \
	if [ -z "$$APP" ]; then \
		echo "Собранное .app не найдено. Сначала выполни 'make build' или 'make run'."; \
		exit 1; \
	fi; \
	PENDING_LIST=$$(python3 -c 'import pathlib, re; p = pathlib.Path("migrations/pending"); files = sorted(p.glob("*.sql"), key=lambda f: (int(m.group(1)) if (m := re.fullmatch(r"v(\d+)(?:_.*)?", f.stem)) else 10**9, f.name)) if p.is_dir() else []; print("\n".join(str(f) for f in files))'); \
	WANT_DEV=0; \
	if [ -n "$$PENDING_LIST" ] || [ "$(DEV)" = "1" ]; then \
		WANT_DEV=1; \
	fi; \
	if [ "$$WANT_DEV" = "1" ] && [ -f "$(PROD_DB_PATH)" ]; then \
		REAL_PROD=$$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$(PROD_DB_PATH)"); \
		REAL_DEV=$$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$(DEV_DB_PATH)"); \
		if [ "$$REAL_PROD" = "$$REAL_DEV" ]; then \
			echo "ERROR: PROD_DB_PATH and DEV_DB_PATH resolve to the same file."; \
			exit 1; \
		fi; \
		mkdir -p "$$(dirname "$(DEV_DB_PATH)")"; \
		rm -f "$(DEV_DB_PATH)" "$(DEV_DB_PATH)-wal" "$(DEV_DB_PATH)-shm"; \
		ESCAPED_DEV=$$(python3 -c 'import sys; print(sys.argv[1].replace("\\", "\\\\").replace("\"", "\\\""))' "$(DEV_DB_PATH)"); \
		echo "Creating DEV snapshot from production DB -> $(DEV_DB_PATH)"; \
		sqlite3 "$(PROD_DB_PATH)" ".backup \"$${ESCAPED_DEV}\""; \
		if [ -n "$$PENDING_LIST" ]; then \
			printf '%s\n' "$$PENDING_LIST" | while IFS= read -r script; do \
				[ -z "$$script" ] && continue; \
				echo "Applying pending migration to DEV DB: $$script"; \
				sqlite3 -bail "$(DEV_DB_PATH)" < "$$script"; \
			done; \
		fi; \
		echo "Launching $$APP in DEV mode (--db $(DEV_DB_PATH))"; \
		open -n "$$APP" --args --db "$(DEV_DB_PATH)"; \
	else \
		if [ "$$WANT_DEV" = "1" ]; then \
			echo "Production DB not found at $(PROD_DB_PATH); falling back to normal launch for initial bootstrap."; \
		fi; \
		EXEC=$$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$$APP/Contents/Info.plist" 2>/dev/null || true); \
		if [ -n "$$EXEC" ]; then \
			pkill -x "$$EXEC" 2>/dev/null || true; \
		fi; \
		echo "Запуск $$APP"; \
		open "$$APP"; \
	fi

run: build
	@$(MAKE) open

clean:
	rm -rf $(APP_DIR)/$(DERIVED_DATA)

logs:
	@log show --style compact --info --predicate 'subsystem == "$(LOG_SUBSYSTEM)"$(if $(CAT), AND category == "$(CAT)")' $(ARGS)

logs-stream:
	@log stream --style compact --level info --predicate 'subsystem == "$(LOG_SUBSYSTEM)"$(if $(CAT), AND category == "$(CAT)")'

# SecKeychainOpen is deprecated; keep warning suppression scoped to this helper.
creds-set:
	@swift -Xfrontend -suppress-warnings scripts/set_coral_credentials.swift "$(KEYCHAIN)"

creds-status:
	@printf 'Keychain: %s\n' "$(KEYCHAIN)"
	@if security find-generic-password \
		-a "coral-club" \
		-s "com.galyuk.asskick.coral.credentials" \
		"$(KEYCHAIN)" >/dev/null 2>&1; then \
		printf 'Coral credentials: OK\n'; \
	else \
		printf 'Coral credentials: MISSING\n'; \
	fi


icons:
	@test -f icon.png || (echo "icon.png not found" && exit 1)
	@rm -rf "$(ICONSET)" && mkdir -p "$(ICONSET)"
	@echo '{"info":{"author":"xcode","version":1}}' > "$(ASSETS)/Contents.json"
	@set -e; for s in 16 32 128 256 512; do \
		sips -s format png -z $$s $$s icon.png --out "$(ICONSET)/icon_$${s}x$${s}.png" >/dev/null; \
		d=$$((s * 2)); \
		sips -s format png -z $$d $$d icon.png --out "$(ICONSET)/icon_$${s}x$${s}@2x.png" >/dev/null; \
	done
	@{ \
		printf '{\n  "images": [\n'; \
		for s in 16 32 128 256 512; do \
			if [ $$s = 512 ]; then sep=""; else sep=","; fi; \
			printf '    {"filename":"icon_%sx%s.png","idiom":"mac","scale":"1x","size":"%sx%s"},\n' $$s $$s $$s $$s; \
			printf '    {"filename":"icon_%sx%s@2x.png","idiom":"mac","scale":"2x","size":"%sx%s"}%s\n' $$s $$s $$s $$s "$$sep"; \
		done; \
		printf '  ],\n  "info": {"author": "xcode", "version": 1}\n}\n'; \
	} > "$(ICONSET)/Contents.json"


cert:
	@if security find-certificate -c "$(CERT_NAME)" "$(KEYCHAIN)" >/dev/null 2>&1; then \
		echo "Certificate already exists in $(KEYCHAIN): $(CERT_NAME)"; \
		security find-identity -v -p codesigning "$(KEYCHAIN)" | grep -F '"$(CERT_NAME)"' || \
			echo "Found in keychain, but not trusted for code signing. Check Keychain Access -> Trust."; \
		exit 0; \
	fi; \
	set -eu; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	pass=$$(/usr/bin/openssl rand -hex 16); \
	printf '%s\n' \
		'[req]' \
		'distinguished_name = dn' \
		'x509_extensions = v3_codesign' \
		'prompt = no' \
		'[dn]' \
		'CN = $(CERT_NAME)' \
		'[v3_codesign]' \
		'basicConstraints = critical,CA:false' \
		'keyUsage = critical,digitalSignature' \
		'extendedKeyUsage = critical,codeSigning' \
		> "$$tmp/openssl.cnf"; \
	/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
		-keyout "$$tmp/key.pem" -out "$$tmp/cert.pem" \
		-config "$$tmp/openssl.cnf"; \
	/usr/bin/openssl pkcs12 -export \
		-inkey "$$tmp/key.pem" -in "$$tmp/cert.pem" \
		-out "$$tmp/cert.p12" -passout "pass:$$pass"; \
	security import "$$tmp/cert.p12" -k "$(KEYCHAIN)" -P "$$pass" \
		-T /usr/bin/codesign -T /usr/bin/security; \
	security add-trusted-cert -r trustRoot -p codeSign -k "$(KEYCHAIN)" "$$tmp/cert.pem"; \
	security find-identity -v -p codesigning "$(KEYCHAIN)" | grep -F '"$(CERT_NAME)"'

sign:
	@test -d "$(APP_BUNDLE)" || { echo "Missing bundle: $(APP_BUNDLE)"; exit 1; }
	codesign --force --deep --sign "$(CERT_NAME)" "$(APP_BUNDLE)"
	codesign --verify --deep --strict --verbose=2 "$(APP_BUNDLE)"

verify-sign:
	codesign -dv --verbose=4 "$(APP_BUNDLE)" 2>&1 | grep -E 'Identifier=|Authority=|Signature=|CDHash='