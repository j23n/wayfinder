# Wayfinder: every command a contributor, an agent and CI run (j23n/apple-ci, README.md).

SHELL := /bin/bash

PROJECT_SPEC := project.yml
XCODEPROJ := Wayfinder.xcodeproj
PROJECT_INPUTS := App/Config/Project.xcconfig App/Config/Info.plist
SCHEME := Wayfinder
PLATFORMS := ios
SWIFT_PACKAGES := Kit

include .apple-ci/apple.mk

.PHONY: help bootstrap test test-pipeline maps publish timetables release screenshots ci-linux ci-macos clean

help:
	@echo "make test          the package's tests (macOS and Linux)"
	@echo "make test-pipeline the tests of what checks new maps and timetables"
	@echo "make build         the app for the iOS Simulator, unsigned"
	@echo "make test-app      the app's tests in the iOS Simulator, and pictures of it in screenshots/"
	@echo "make maps          builds the maps in TestMaps again from OpenStreetMap (pipeline/README.md)"
	@echo "make publish       puts the maps in TestMaps and Maps where the app downloads them (pipeline/README.md)"
	@echo "make timetables    brings the published maps' timetables up to date (pipeline/README.md)"
	@echo "make release       builds, checks and publishes the maps of all regions (pipeline/README.md)"
	@echo "make clean         deletes what was built, but not the articles and the map runs' files"
	@echo "make ci-linux | ci-macos   what CI runs"

bootstrap: tools project

test: swift-test

test-pipeline:
	python3 -W ignore::ResourceWarning -m unittest discover -s pipeline/tests

maps:
	pipeline/build.py gordes
	pipeline/build.py bologna

# Only the owner's Mac runs it, or an agent that the owner asked.
publish:
	pipeline/publish.py

timetables:
	pipeline/weekly.py

# Every region's map. It carries on where it stopped.
release:
	pipeline/release.py

# The pictures that App/UITests took on its way through the app.
screenshots:
	@rm -rf screenshots && mkdir -p screenshots
	@xcrun xcresulttool export attachments --path '$(TEST_RESULTS)/ios.xcresult' --output-path screenshots >/dev/null || true

ci-linux: test test-pipeline

ci-macos:
	@status=0; $(MAKE) --no-print-directory test-app || status=$$?; $(MAKE) --no-print-directory screenshots; exit $$status

# The articles, the pictures and the folders of the map runs stay, because some of it can't be made again or takes long.
clean:
	rm -rf $(XCODEPROJ)
	@[ ! -d .build ] || find .build -mindepth 1 -maxdepth 1 ! -name 'articles.sqlite*' ! -name 'pictures.sqlite*' ! -name qrank.csv.gz ! -name release ! -name weekly ! -name maps -exec rm -rf {} +
