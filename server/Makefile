# Reaction Studio download server
UV ?= uv
PY := .venv/bin/python

.PHONY: setup run test smoke update-ytdlp install-launchd uninstall-launchd

setup:            ## create .venv with all deps (+ deno for YouTube if missing)
	$(UV) sync
	@command -v deno >/dev/null || (command -v brew >/dev/null && brew install deno) || echo "Install deno for full YouTube support"
	@command -v ffmpeg >/dev/null || echo "ffmpeg missing: brew install ffmpeg"

run:              ## start the server (prints LAN URL + token)
	$(PY) -m app

test:             ## unit/API tests (yt-dlp mocked)
	$(PY) -m pytest -q

smoke:            ## live test against a running server: make smoke [URL=...] [TOKEN=...]
	scripts/smoke_platforms.sh $(URL) $(TOKEN)

update-ytdlp:     ## sites change often: update yt-dlp (+ its YouTube JS solver)
	$(UV) lock --upgrade-package yt-dlp --upgrade-package yt-dlp-ejs
	$(UV) sync
	$(PY) -c "import yt_dlp; print('yt-dlp', yt_dlp.version.__version__)"

PLIST := $(HOME)/Library/LaunchAgents/com.reactionstudio.server.plist

install-launchd:  ## start automatically at login (logs in data/server.log)
	mkdir -p data
	sed -e "s#__SERVER_DIR__#$(CURDIR)#g" launchd/com.reactionstudio.server.plist > "$(PLIST)"
	-launchctl bootout gui/$$(id -u) "$(PLIST)" 2>/dev/null
	launchctl bootstrap gui/$$(id -u) "$(PLIST)"
	@echo "Logs: $(CURDIR)/data/server.log"

uninstall-launchd: ## stop the login item (the plist file itself is left in ~/Library/LaunchAgents)
	-launchctl bootout gui/$$(id -u) "$(PLIST)" 2>/dev/null
	@echo "Stopped. Delete $(PLIST) by hand if you no longer want it."
