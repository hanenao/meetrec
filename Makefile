APP_NAME       := MeetRec
# tagpr がリリース時に Info.plist のバージョンを更新する
VERSION        := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
CONFIG         ?= debug
BUILD_DIR      := build
DIST_DIR       := dist
SWIFT_SOURCES  := Package.swift Sources Tests
APP_BUNDLE     := $(BUILD_DIR)/$(APP_NAME).app
SIGN_IDENTITY  ?= -

XCODE_PLUGIN_DIR := /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
ifneq ($(wildcard $(XCODE_PLUGIN_DIR)/libSwiftUIMacros.dylib),)
SWIFT_FLAGS    += -Xswiftc -plugin-path -Xswiftc $(XCODE_PLUGIN_DIR)
endif

.PHONY: help resolve build release bundle bundle-release run run-fg test fmt lint version clean dmg install-speech

help: ## 利用可能なタスク一覧を表示
	@echo "$(APP_NAME) v$(VERSION) タスクランナー"
	@echo ""
	@grep -E '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

resolve: ## SwiftPM 依存パッケージを解決
	swift package resolve

build: ## デバッグビルドを実行
	swift build -c debug $(SWIFT_FLAGS)

release: ## リリースビルドを実行
	swift build -c release $(SWIFT_FLAGS)

bundle: build ## デバッグビルドから .app バンドルを生成
	@chmod +x scripts/bundle-app.sh
	@./scripts/bundle-app.sh "$(APP_NAME)" "debug" "$(BUILD_DIR)" "$(SIGN_IDENTITY)"

bundle-release: release ## リリースビルドから .app バンドルを生成
	@chmod +x scripts/bundle-app.sh
	@./scripts/bundle-app.sh "$(APP_NAME)" "release" "$(BUILD_DIR)" "$(SIGN_IDENTITY)"

run: bundle ## .app バンドルをビルドして macOS アプリとして起動
	open "$(APP_BUNDLE)"

run-fg: bundle ## .app バンドルをフォアグラウンドで起動（標準出力ログ表示）
	"$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"

test: ## ユニットテストを実行
	swift test $(SWIFT_FLAGS)

fmt: ## コードを整形
	swift format --in-place --parallel --recursive $(SWIFT_SOURCES)

lint: ## 整形とコーディング規約を確認
	swift format lint --strict --parallel --recursive $(SWIFT_SOURCES)

version: ## アプリのバージョンを表示
	@echo "$(VERSION)"

dmg: bundle-release ## リリース .app から配布用 .dmg を作成
	@chmod +x scripts/build-dmg.sh
	@./scripts/build-dmg.sh "$(APP_NAME)" "$(VERSION)" "$(BUILD_DIR)" "$(DIST_DIR)"

install-speech: ## speech.cpp CLI（Haas-ja-v1.5 実行用）をインストール
	curl -fsSL https://raw.githubusercontent.com/nyosegawa/speech.cpp/main/install.sh | sh -s -- --no-modify-path

clean: ## ビルド成果物を削除
	rm -rf .build "$(BUILD_DIR)" "$(DIST_DIR)"
