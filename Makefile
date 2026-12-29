.PHONY: test build release install run clean

test:
	swift test

build:
	swift build

release:
	swift build -c release

install:
	./scripts/build-app.sh

run:
	open "/Applications/DroidDeck.app"

clean:
	swift package clean
