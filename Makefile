# Wayfinder: every command a contributor, an agent and CI run (j23n/apple-ci, README.md).

SHELL := /bin/bash

PROJECT_SPEC := project.yml
XCODEPROJ := Wayfinder.xcodeproj
PROJECT_INPUTS := App/Config/Project.xcconfig App/Config/Info.plist
SCHEME := Wayfinder
PLATFORMS := ios
SWIFT_PACKAGES := Kit

include .apple-ci/apple.mk

.PHONY: help bootstrap test maps publish screenshots ci-linux ci-macos clean

help:
	@echo "make test          the package's tests (macOS and Linux)"
	@echo "make build         the app for the iOS Simulator, unsigned"
	@echo "make test-app      the app's tests in the iOS Simulator, and pictures of it in screenshots/"
	@echo "make maps          builds the maps in App/Maps again from OpenStreetMap (pipeline/README.md)"
	@echo "make publish       puts the maps in App/Maps and Maps where the app downloads them (pipeline/README.md)"
	@echo "make ci-linux | ci-macos   what CI runs"

bootstrap: tools project

test: swift-test

maps:
	pipeline/build.py gordes
	pipeline/build.py bologna

# Only the owner's Mac runs it, or an agent that the owner asked.
publish:
	pipeline/publish.py

# The pictures that App/UITests took on its way through the app.
screenshots:
	@rm -rf screenshots && mkdir -p screenshots
	@xcrun xcresulttool export attachments --path '$(TEST_RESULTS)/ios.xcresult' --output-path screenshots >/dev/null || true

ci-linux: test

ci-macos:
	@status=0; $(MAKE) --no-print-directory test-app || status=$$?; $(MAKE) --no-print-directory screenshots; exit $$status

clean:
	rm -rf $(XCODEPROJ) .build
