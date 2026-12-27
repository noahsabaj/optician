# Optician: shortcuts for the build and check scripts. `make help` lists them.

# Use Xcode.app's toolchain when installed, even if xcode-select still points at
# the Command Line Tools: xcodebuild (test) and SwiftLint's SourceKit need it.
ifneq (,$(wildcard /Applications/Xcode.app))
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
# git hooks inherit SDKROOT for the Command Line Tools SDK from the git shim; with
# Xcode's swiftc that pairs a compiler and an SDK of different Swift versions.
unexport SDKROOT
endif

CATALOG := Crisp/Resources/Localizable.xcstrings
SWIFT_SOURCES := Crisp/*/*.swift
SWIFTC_BASE := -swift-version 6 -parse-as-library -import-objc-header Crisp/Crisp-Bridging-Header.h
SWIFTC_FLAGS := -O $(SWIFTC_BASE) \
                -framework AppKit -framework SwiftUI -framework IOKit -framework CoreAudio \
                -Xlinker -undefined -Xlinker dynamic_lookup

.DEFAULT_GOAL := help
.PHONY: help install compile project test lint loc-check translations brand-check typecheck-x86 check build clean

help:
	@echo "make install    build Optician, put it in /Applications and open it (dev.sh)"
	@echo "make build      build and sign build/Optician.app only"
	@echo "make compile    compile the binary only, a quick build check"
	@echo "make test       run the unit tests"
	@echo "make check      lint, tests, x86_64 typecheck, localization, translation and name checks: everything CI enforces"
	@echo "make clean      remove build artifacts"

install:
	./dev.sh

build:
	./dev.sh --no-install

compile:
	swiftc $(SWIFTC_FLAGS) $(SWIFT_SOURCES) -o Crisp-bin

project:
	xcodegen generate

# Warnings are errors here (the baseline is zero, issue #47), so a PR that
# introduces one fails make check and CI. `make compile` stays permissive for
# mid-iteration builds.
test: project
	xcodebuild -quiet test -project Crisp.xcodeproj -scheme Crisp \
		-destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
		SWIFT_TREAT_WARNINGS_AS_ERRORS=YES

lint:
	@command -v swiftlint >/dev/null || { echo "SwiftLint not installed: brew install swiftlint"; exit 1; }
	swiftlint lint --strict --quiet

# Every key the code uses must exist in the String Catalog: a missing one silently falls
# back to English (#34). scripts/i18n-missing-allowlist.txt holds the known gaps.
# The export writes every key it extracts into the catalog, so the check would pass
# for a key the committed catalog lacks. Put the file back before checking it.
# And the placeholders must match: a translated %d where English has %@ can crash.
loc-check: project
	mkdir -p build && cp $(CATALOG) build/Localizable.xcstrings.orig
	xcodebuild -quiet -exportLocalizations -project Crisp.xcodeproj \
		-localizationPath build/loc CODE_SIGNING_ALLOWED=NO \
		SWIFT_EMIT_LOC_STRINGS=YES; status=$$?; \
		cp build/Localizable.xcstrings.orig $(CATALOG); exit $$status
	python3 scripts/check-localization-keys.py build/loc/en.xcloc $(CATALOG) scripts/i18n-missing-allowlist.txt
	python3 scripts/check-format-specifiers.py $(CATALOG)

# Every text in every language.
translations:
	python3 scripts/check-translations.py $(CATALOG)

# Intel Macs build the x86_64 code, and nothing here runs it: an `#if arch(arm64)` block that
# a caller outside it depends on (#110) would only fail there.
typecheck-x86:
	swiftc -typecheck -target x86_64-apple-macos14.0 $(SWIFTC_BASE) $(SWIFT_SOURCES)

# What people read says Optician, also after a merge from Crisp.
brand-check:
	./scripts/brand-strings.py --check

# Everything CI enforces, locally.
check: lint brand-check test typecheck-x86 loc-check translations
	@echo "check passed"

clean:
	rm -f Crisp-bin
	rm -rf build
