# RV24 Mirror: sends this Mac's screen to the RV24 app on your iPhone (see README.md).
#
# The helper runs as a small app, "RV24 Mirror", so macOS asks for Screen Recording permission
# for it rather than for your terminal. Put `SIGN = <identity>` in Signing.mk (not committed) to
# sign it with your development certificate; then the permission survives rebuilds.

APP := build/RV24 Mirror.app
ZIP := build/RV24-Mirror-macOS.zip
SIGN ?= -
-include Signing.mk
# UNIVERSAL=1 builds for Apple Silicon and Intel Macs in one app.
ARCHS := $(if $(UNIVERSAL),--arch arm64 --arch x86_64)
# VERSION=1.2.0 stamps that version into the app (a release sets it from its tag).
VERSION ?=

.DEFAULT_GOAL := help
.PHONY: help mirror app zip test clean

help:              ## list the targets
	@grep -hE '^[a-z]+:.*##' $(MAKEFILE_LIST) | sed -E 's/:.*## /\t/'

mirror: app        ## build and run: make mirror [WINDOW="Google Chrome"] [SCREEN=2]
	@echo "Starting RV24 Mirror. Press Ctrl-C to stop."
	@trap 'pkill -x rv24-mirror 2>/dev/null; exit 0' INT TERM; \
	open -W -n --stdout "$$(tty)" --stderr "$$(tty)" "$(APP)" --args \
		$(if $(WINDOW),--window "$(WINDOW)") $(if $(SCREEN),--display $(SCREEN))

app:               ## build "RV24 Mirror.app" into build/
	swift build -c release --product rv24-mirror $(ARCHS)
	@rm -rf "$(APP)" build/AppIcon.iconset
	@mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources" build/AppIcon.iconset
	@cp "$$(swift build -c release $(ARCHS) --show-bin-path)/rv24-mirror" "$(APP)/Contents/MacOS/rv24-mirror"
	@cp Info.plist "$(APP)/Contents/Info.plist"
	$(if $(VERSION),@/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" \
		-c "Set :CFBundleVersion $(VERSION)" "$(APP)/Contents/Info.plist")
	@for s in 16 32 128 256 512; do \
		sips -z $$s $$s ../branding/rv24-icon-1024.png --out build/AppIcon.iconset/icon_$${s}x$${s}.png >/dev/null; \
		sips -z $$((s*2)) $$((s*2)) ../branding/rv24-icon-1024.png --out build/AppIcon.iconset/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	@iconutil -c icns build/AppIcon.iconset -o "$(APP)/Contents/Resources/AppIcon.icns"
	@codesign --force --sign "$(SIGN)" "$(APP)"
	@echo "Built $(APP)"

zip:               ## the download for a GitHub release: make zip [VERSION=1.2.0]
	$(MAKE) app UNIVERSAL=1 SIGN=-
	@rm -f "$(ZIP)"
	@ditto -c -k --norsrc --noextattr --keepParent "$(APP)" "$(ZIP)"
	@echo "Built $(ZIP)"

test:              ## end-to-end test: encoder -> loopback -> receiver -> MP4 (needs ffmpeg)
	python3 -I test_harness/run_tests.py

clean:             ## remove build output
	rm -rf .build build
