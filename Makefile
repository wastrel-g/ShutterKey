BUILD := build
APP := $(BUILD)/ShutterKey.app
CONTENTS := $(APP)/Contents
SWIFT := xcrun swiftc
ARCH := $(shell uname -m)
BASE_FLAGS := -swift-version 6 -warnings-as-errors -parse-as-library
FLAGS := $(BASE_FLAGS) -target $(ARCH)-apple-macosx14.0
SOURCES := $(sort $(wildcard Sources/*.swift))
LIB := $(filter-out Sources/ShutterKeyApp.swift,$(SOURCES))
PROFILE := Resources/ShutterKey-Camera.mobileconfig Resources/ShutterKey-Camera-en.mobileconfig
SIGN_IDENTITY ?= -
INSTALL_DIR ?= $(HOME)/Applications

.PHONY: all app install run test preview verify clean
all: app
app: $(CONTENTS)/_CodeSignature/CodeResources

$(BUILD):
	mkdir -p "$@"

$(BUILD)/ShutterKey: $(SOURCES) Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) -Osize -whole-module-optimization $(SOURCES) -o "$@"

$(BUILD)/ShutterKey.icns: Tools/DrawIcon.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) Tools/DrawIcon.swift -o $(BUILD)/draw-icon
	$(BUILD)/draw-icon $(BUILD)/ShutterKey.iconset
	iconutil -c icns $(BUILD)/ShutterKey.iconset -o "$@"

$(CONTENTS)/_CodeSignature/CodeResources: $(BUILD)/ShutterKey $(BUILD)/ShutterKey.icns Resources/Info.plist $(PROFILE)
	plutil -lint -- Resources/Info.plist $(PROFILE)
	mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Resources"
	cp Resources/Info.plist "$(CONTENTS)/"
	cp $(BUILD)/ShutterKey "$(CONTENTS)/MacOS/"
	cp $(BUILD)/ShutterKey.icns $(PROFILE) "$(CONTENTS)/Resources/"
	codesign --force --options runtime --timestamp=none --sign "$(SIGN_IDENTITY)" "$(APP)"

verify: app
	codesign --verify --strict --verbose=2 "$(APP)"
	for file in $(PROFILE); do cmp "$$file" "$(CONTENTS)/$$file" || exit 1; done

install: verify
	mkdir -p "$(INSTALL_DIR)"
	@test ! -e "$(INSTALL_DIR)/ShutterKey.app" && test ! -L "$(INSTALL_DIR)/ShutterKey.app" || { echo "ShutterKey.app already exists in $(INSTALL_DIR)."; exit 1; }
	ditto "$(APP)" "$(INSTALL_DIR)/ShutterKey.app"
	codesign --verify --strict "$(INSTALL_DIR)/ShutterKey.app"

run: verify
	open "$(APP)"

$(BUILD)/tests: $(LIB) Tests/Tests.swift Tests/UpdateTests.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) $(LIB) Tests/Tests.swift Tests/UpdateTests.swift -o "$@"

test: verify $(BUILD)/tests
	$(BUILD)/tests "$(APP)" -AppleLanguages '(ru)'
	$(BUILD)/tests "$(APP)" -AppleLanguages '(en)'
	/bin/zsh Tests/BundleIntegrity.zsh "$(APP)"

$(BUILD)/preview: $(LIB) Tools/Preview.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) $(LIB) Tools/Preview.swift -o "$@"

preview: app $(BUILD)/preview
	$(BUILD)/preview $(MODE)

# Run explicitly on a Mac where the camera restriction is already active.
.PHONY: check-camera
$(BUILD)/camera-check: Tests/CameraCheck.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) Tests/CameraCheck.swift -o "$@"

check-camera: $(BUILD)/camera-check
	$(BUILD)/camera-check

$(BUILD)/slices/%/ShutterKey: $(SOURCES) Makefile | $(BUILD)
	mkdir -p "$(@D)"
	$(SWIFT) $(BASE_FLAGS) -target $*-apple-macosx14.0 -Osize -whole-module-optimization $(SOURCES) -o "$@"

$(BUILD)/installer/design: Tools/Installer.swift Tools/Theme.swift Makefile | $(BUILD)
	mkdir -p "$(@D)"
	$(SWIFT) $(FLAGS) Tools/Installer.swift Tools/Theme.swift -o "$@"

.PHONY: package
package: test $(BUILD)/installer/design $(BUILD)/slices/arm64/ShutterKey $(BUILD)/slices/x86_64/ShutterKey
	/bin/zsh Tools/Package.zsh "$(BUILD)" "$(SIGN_IDENTITY)"

clean:
	rm -rf build

$(BUILD)/header: Tools/Header.swift Tools/Theme.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) Tools/Theme.swift Tools/Header.swift -o "$@"

.PHONY: docs
docs: app $(BUILD)/header $(BUILD)/preview
	mkdir -p Docs
	$(BUILD)/header Docs $(BUILD)/ShutterKey.iconset/icon_256x256.png
	for language in ru en; do \
		PREVIEW_THEME=light PREVIEW_OUTPUT="Docs/menu-$$language-light.png" $(BUILD)/preview locked -AppleLanguages "($$language)" || exit 1; \
		PREVIEW_THEME=dark PREVIEW_OUTPUT="Docs/menu-$$language-dark.png" $(BUILD)/preview free -AppleLanguages "($$language)" || exit 1; \
	done

.PHONY: lint format check-release
lint:
	xcrun swift-format lint --strict Sources/*.swift Tests/*.swift Tools/*.swift

format:
	xcrun swift-format format --in-place Sources/*.swift Tests/*.swift Tools/*.swift

$(BUILD)/release-check: Sources/Updates.swift Sources/Release.swift Sources/Localization.swift Tests/ReleaseCheck.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) Sources/Updates.swift Sources/Release.swift Sources/Localization.swift Tests/ReleaseCheck.swift -o "$@"

$(BUILD)/sign-update: Sources/Release.swift Tools/SignUpdate.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) Sources/Release.swift Tools/SignUpdate.swift -o "$@"

.PHONY: create-release-key sign-update test-update test-menu
$(BUILD)/menu-check: $(LIB) Tests/UpdateMenu.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) $(LIB) Tests/UpdateMenu.swift -o "$@"

test-menu: app $(BUILD)/menu-check
	$(BUILD)/menu-check "$(APP)"

$(BUILD)/update-fixture: $(LIB) Tests/UpdateIntegration.swift Makefile | $(BUILD)
	$(SWIFT) $(FLAGS) $(LIB) Tests/UpdateIntegration.swift -o "$@"

test-update: $(BUILD)/update-fixture
	/bin/zsh Tests/UpdateIntegration.zsh "$(BUILD)/update-fixture"

create-release-key: $(BUILD)/sign-update
	$(BUILD)/sign-update create-key

VERSION = $$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
UPDATE_KEY = $$(plutil -extract ShutterKeyUpdatePublicKey raw Resources/Info.plist)

sign-update: $(BUILD)/sign-update
	$(BUILD)/sign-update sign "$(VERSION)" "$(UPDATE_KEY)" "$(BUILD)/dist/ShutterKey.zip"
	cd $(BUILD)/dist && shasum -a 256 ShutterKey.dmg ShutterKey.zip ShutterKey.update.json > SHA256SUMS

check-release: $(BUILD)/release-check
	$(BUILD)/release-check "$(VERSION)" "$(UPDATE_KEY)"
