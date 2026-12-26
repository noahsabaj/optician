# Optician: shortcuts for the build and check scripts. `make help` lists them.

# Use Xcode.app's toolchain when installed, even if xcode-select still points at
# the Command Line Tools: xcodebuild (test) and SwiftLint's SourceKit need it.
ifneq (,$(wildcard /Applications/Xcode.app))
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
# git hooks inherit SDKROOT for the Command Line Tools SDK from the git shim; with
# Xcode's swiftc that pairs a compiler and an SDK of different Swift versions.
unexport SDKROOT
endif

SWIFT_SOURCES := Crisp/App/*.swift Crisp/Models/*.swift Crisp/Services/*.swift \
                 Crisp/Views/*.swift Crisp/Utilities/*.swift
SWIFTC_FLAGS := -O -swift-version 6 -parse-as-library \
                -import-objc-header Crisp/Crisp-Bridging-Header.h \
                -framework AppKit -framework SwiftUI -framework IOKit -framework CoreAudio \
                -F vendor/Sparkle -framework Sparkle \
                -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
                -Xlinker -undefined -Xlinker dynamic_lookup

.DEFAULT_GOAL := help
.PHONY: help install compile test lint loc-check brand-check typecheck-x86 check build clean vendor

# Sparkle framework, pinned + cached in vendor/ (needed to compile and to
# generate the Xcode project's framework reference).
vendor:
	@./scripts/fetch-sparkle.sh

help:
	@echo "make install    build Optician, put it in /Applications and open it (dev.sh)"
	@echo "make build      build and sign build/Optician.app only"
	@echo "make compile    compile the binary only, a quick build check"
	@echo "make test       run the unit tests"
	@echo "make check      lint, tests, x86_64 typecheck, localization and name checks: everything CI enforces"
	@echo "make clean      remove build artifacts"

install:
	./dev.sh

build:
	./dev.sh --no-install

compile: vendor
	swiftc $(SWIFTC_FLAGS) $(SWIFT_SOURCES) -o Crisp-bin

# Warnings are errors here (the baseline is zero, issue #47), so a PR that
# introduces one fails make check and CI. `make compile` stays permissive for
# mid-iteration builds.
test: vendor
	xcodegen generate
	xcodebuild -quiet test -project Crisp.xcodeproj -scheme Crisp \
		-destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
		SWIFT_TREAT_WARNINGS_AS_ERRORS=YES

lint:
	@command -v swiftlint >/dev/null || { echo "SwiftLint not installed: brew install swiftlint"; exit 1; }
	swiftlint lint --strict --quiet

# Same check as CI's "Check localization keys" step: every key the code uses
# must exist in the String Catalog (missing keys silently fall back to English).
# The export writes every key it extracts into the catalog, so the check would pass
# for a key the committed catalog lacks. Put the file back before checking it.
loc-check: vendor
	xcodegen generate
	mkdir -p build && cp Crisp/Resources/Localizable.xcstrings build/Localizable.xcstrings.orig
	xcodebuild -quiet -exportLocalizations -project Crisp.xcodeproj \
		-localizationPath build/loc CODE_SIGNING_ALLOWED=NO \
		SWIFT_EMIT_LOC_STRINGS=YES; status=$$?; \
		cp build/Localizable.xcstrings.orig Crisp/Resources/Localizable.xcstrings; exit $$status
	python3 scripts/check-localization-keys.py build/loc/en.xcloc \
		Crisp/Resources/Localizable.xcstrings scripts/i18n-missing-allowlist.txt
	python3 scripts/check-format-specifiers.py Crisp/Resources/Localizable.xcstrings

# The release binary is universal, and code that only compiles on arm64 (an
# `#if arch(arm64)` block that a caller outside it depends on, which is how #110
# first failed the hook) breaks the x86_64 slice. Typechecking that slice takes
# seconds where the universal build takes minutes, so it runs on every check.
typecheck-x86: vendor
	swiftc -typecheck -target x86_64-apple-macos14.0 -swift-version 6 \
		-parse-as-library -import-objc-header Crisp/Crisp-Bridging-Header.h \
		-F vendor/Sparkle $(SWIFT_SOURCES)

# What people read says Optician, also after a merge from Crisp.
brand-check:
	./scripts/brand-strings.py --check

# Everything CI enforces, locally.
check: lint brand-check test typecheck-x86 loc-check
	@echo "check passed"

clean:
	rm -f Crisp-bin
	rm -rf build
