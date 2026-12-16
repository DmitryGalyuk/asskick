APP_DIR      := app
SCHEME       := AssKickApp
DESTINATION  := platform=macOS
DERIVED_DATA := .build/DerivedData

.DEFAULT_GOAL := build

.PHONY: help gen build release test run clean

help:
	@echo "Доступные таргеты:"
	@echo "  make build    — обновить .xcodeproj и собрать Debug-версию"
	@echo "  make run      — собрать, закрыть старый процесс и открыть свежее .app"
	@echo "  make test     — прогнать юнит-тесты"
	@echo "  make release  — собрать Release-версию"
	@echo "  make gen      — перегенерировать .xcodeproj через xcodegen"
	@echo "  make clean    — удалить артефакты сборки (DerivedData)"

gen:
	cd $(APP_DIR) && xcodegen generate

build: gen
	cd $(APP_DIR) && xcodebuild build \
		-scheme $(SCHEME) \
		-configuration Debug \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)

release: gen
	cd $(APP_DIR) && xcodebuild build \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)

test: gen
	cd $(APP_DIR) && xcodebuild test \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)

run: build
	@APP=$$(find $(APP_DIR)/$(DERIVED_DATA)/Build/Products/Debug -maxdepth 1 -name "*.app" | head -n 1); \
	if [ -z "$$APP" ]; then \
		echo "Ошибка: .app не найден в $(APP_DIR)/$(DERIVED_DATA)/Build/Products/Debug"; \
		exit 1; \
	fi; \
	EXEC=$$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$$APP/Contents/Info.plist" 2>/dev/null); \
	if [ -n "$$EXEC" ]; then \
		pkill -x "$$EXEC" 2>/dev/null || true; \
	fi; \
	echo "Запуск $$APP"; \
	open "$$APP"

clean:
	rm -rf $(APP_DIR)/$(DERIVED_DATA)