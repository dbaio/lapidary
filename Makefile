# There is no download: you build Lapidary yourself. See README.md.
IDENTITY  ?= Lapidary Local Signing
BUNDLE_ID := io.github.dbaio.lapidary
VERSION   := 0.2.0
APP       := $(HOME)/Applications/Lapidary.app
STAGE     := .build/install/Lapidary.app

.PHONY: setup-signing build install test

setup-signing:
	@./scripts/setup-signing.sh

build:
	swift build -c release --arch arm64

# Signing with the local identity keeps the code identity stable across rebuilds, and macOS ties
# the Accessibility permission to that identity.
#
# The bundle is put together and signed in the build folder first, so a signing failure stops
# here and leaves the installed app alone.
#
# Config/Info.plist names its values the way Xcode fills them in, so the same file serves both.
install: build
	@set -e; \
	BIN_DIR=$$(swift build -c release --arch arm64 --show-bin-path); \
	rm -rf "$(STAGE)"; \
	mkdir -p "$(STAGE)/Contents/MacOS" "$(STAGE)/Contents/Resources"; \
	cp -f "$$BIN_DIR/Lapidary" "$(STAGE)/Contents/MacOS/Lapidary"; \
	sed -e 's/\$$(PRODUCT_BUNDLE_IDENTIFIER)/$(BUNDLE_ID)/' -e 's/\$$(MARKETING_VERSION)/$(VERSION)/' \
		-e "s/\\\$$(CURRENT_PROJECT_VERSION)/$$(date +%s)/" Config/Info.plist >"$(STAGE)/Contents/Info.plist"; \
	plutil -lint -s "$(STAGE)/Contents/Info.plist"; \
	for bundle in "$$BIN_DIR"/*.bundle; do \
		if [ -e "$$bundle" ]; then cp -R "$$bundle" "$(STAGE)/Contents/Resources/"; fi; \
	done; \
	codesign --force --sign "$(IDENTITY)" --identifier $(BUNDLE_ID) "$(STAGE)"; \
	codesign --verify --strict "$(STAGE)"; \
	pkill -x Lapidary 2>/dev/null || true; \
	rm -rf "$(APP)/Contents"; \
	ditto "$(STAGE)" "$(APP)"; \
	open "$(APP)"; \
	echo "Installed $(APP)"

test:
	swift test --package-path Packages/Core
