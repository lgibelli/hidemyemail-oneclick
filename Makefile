APP := build/HideMyEmail OneClick.app

.PHONY: app test install run clean

app:
	scripts/build-app.sh

test:
	swift test

install: app
	rm -rf "/Applications/HideMyEmail OneClick.app"
	cp -R "$(APP)" /Applications/
	open "/Applications/HideMyEmail OneClick.app"

run: app
	open "$(APP)"

clean:
	rm -rf .build build
