.PHONY: runtime test build release install run clean probe-static package audit-app

runtime:
	./scripts/prepare-runtime.sh

test:
	swift test

build:
	swift build

release:
	swift build -c release

package:
	./scripts/build-app.sh --local

install:
	./scripts/build-app.sh

run:
	open "/Applications/DroidDeck.app"

clean:
	swift package clean

probe-static:
	scripts/probe-emulator --static

audit-app:
	scripts/release-audit --app "/Applications/DroidDeck.app" --report docs/release-audit.md
