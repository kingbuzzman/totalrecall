PREFIX ?= $(HOME)/.local
VERSION := $(shell cat VERSION)
# What the tools report, and what the files they write say made them: VERSION as is with FINAL=1, which the integration
# workflow sets only when building what release.yml will publish; VERSION-dev<commit> in any other CI build, which is
# that commit as it is; VERSION-dev<commit>.YYYYMMDD.HHMMSS anywhere else, the commit it was built from and the local time
# of the build, which may hold changes not committed yet: so a recording, or a speaker's clip, can be traced to the code
# that made it.
ifeq ($(FINAL),1)
BUILD_VERSION := $(VERSION)
else ifeq ($(CI),true)
BUILD_VERSION := $(VERSION)-dev$(shell git rev-parse --short HEAD)
else
BUILD_VERSION := $(VERSION)-dev$(shell git rev-parse --short HEAD).$(shell date +%Y%m%d.%H%M%S)
endif
ARCH := $(shell uname -m)
# Everything a build makes goes in BUILD, so make clean deletes just that: the tools (bin), SwiftPM's builds (swiftpm and
# swiftpm-coverage), speexdsp, the Info.plists, the release tarball, the test results and the coverage report.
BUILD := build
BIN := $(BUILD)/bin
TOOLS := $(BIN)/totalrecall $(BIN)/transcribe
# Every swift command takes it, so SwiftPM builds in BUILD rather than its default .build.
SWIFTPM := --scratch-path $(BUILD)/swiftpm
RELEASE := $(BUILD)/totalrecall-$(VERSION)-macos-$(ARCH).tar.gz
# The menu bar app, as release.yml publishes it beside the tarball: zipped with ditto, which keeps the bundle and its
# signature as Finder does.
RELEASE_APP := $(BUILD)/TotalRecall-$(VERSION)-macos-$(ARCH).zip
# Oldest macOS the tools run on, as in Package.swift; older versions refuse to launch them.
MACOS_MIN := 26.0
# speexdsp is built from source for MACOS_MIN and linked statically, so the binary runs without Homebrew.
SPEEXDSP_VERSION := 1.2.1
SPEEXDSP_SHA256 := 8c777343e4a6399569c72abc38a95b24db56882c83dbdb6c6424a5f4aeb54d3d
SPEEXDSP_URL := https://ftp.osuosl.org/pub/xiph/releases/speex/speexdsp-$(SPEEXDSP_VERSION).tar.gz
# One folder per version, macOS minimum and build recipe, so changing any of them builds it afresh. Bump SPEEXDSP_RECIPE
# when changing how it is built, or CI reuses its cached copy.
SPEEXDSP_RECIPE := 2
SPEEXDSP := $(CURDIR)/$(BUILD)/speexdsp/$(SPEEXDSP_VERSION)-macos$(MACOS_MIN)-r$(SPEEXDSP_RECIPE)
SPEEXDSP_CFLAGS := -O2 -mmacosx-version-min=$(MACOS_MIN)
# Where Package.swift's CSpeexDSP finds it.
export PKG_CONFIG_PATH := $(SPEEXDSP)/lib/pkgconfig
SOURCES := Package.swift $(shell find Sources -type f)
# Each tool is signed with this certificate from the keychain, so macOS sees the same app across rebuilds and keeps its
# permissions. CI builds, or any with CODESIGN_IDENTITY= (empty), keep the linker's ad-hoc signature. The identifier is
# the tool's CFBundleIdentifier.
ifeq ($(CI),true)
CODESIGN_IDENTITY ?=
else
CODESIGN_IDENTITY ?= TotalRecall Local
endif
SIGN =$(if $(CODESIGN_IDENTITY),codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier local.$(notdir $@) $@)
INFO_PLIST = -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker $(CURDIR)/$(BUILD)/$(1)/Info.plist
# The models transcribe --identify-speakers tells voices apart with, made by scripts/convert-speaker-model.py, and finds
# who talks when with, made by scripts/convert-segmentation-model.py, are built into transcribe: each Core ML package's
# model and its weights go into a section each, as SpeakerModel reads them.
SPEAKER_MODELS := Models/SpeakerEmbedding.mlpackage Models/SpeakerSegmentation.mlpackage
SPEAKER_MODEL_FILES := $(foreach model,$(SPEAKER_MODELS),$(model)/Data/com.apple.CoreML/model.mlmodel \
	$(model)/Data/com.apple.CoreML/weights/weight.bin)
SPEAKER_MODEL_SECTION = -Xlinker -sectcreate -Xlinker __TEXT -Xlinker $(1) -Xlinker $(CURDIR)/Models/$(2).mlpackage/$(3)
SPEAKER_MODEL_SECTIONS := \
	$(call SPEAKER_MODEL_SECTION,__voice_model,SpeakerEmbedding,Data/com.apple.CoreML/model.mlmodel) \
	$(call SPEAKER_MODEL_SECTION,__voice_weights,SpeakerEmbedding,Data/com.apple.CoreML/weights/weight.bin) \
	$(call SPEAKER_MODEL_SECTION,__seg_model,SpeakerSegmentation,Data/com.apple.CoreML/model.mlmodel) \
	$(call SPEAKER_MODEL_SECTION,__seg_weights,SpeakerSegmentation,Data/com.apple.CoreML/weights/weight.bin)
# One build of the tools and the tests, instrumented for coverage. A debug build, the only kind in which SwiftPM gives the
# tests' @testable imports of the tools their own entry point (in a release build with -enable-testing, Xcode 26's test
# runner starts transcribe instead of the tests); the tools must come from the same build for their coverage to add up
# with the tests'. Both tools get totalrecall's Info.plist, which only matters for their version.
COVERAGE_FLAGS := -c debug --scratch-path $(BUILD)/swiftpm-coverage \
	-Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping $(call INFO_PLIST,TotalRecall) $(SPEAKER_MODEL_SECTIONS)
# The menu bar app: the TotalRecallApp product in a bundle, with its Info.plist and its icons, which actool compiles from
# Resources; actool comes with Xcode, not the Command Line Tools. Signed like the tools, or ad hoc without a certificate,
# so macOS keeps its permissions across rebuilds. make install-app copies it into APP_DIR.
APP := $(BUILD)/TotalRecall.app
APP_RESOURCES := $(shell find Resources -type f)
APP_DIR ?= $(HOME)/Applications
# Lowest line coverage, in percent, that make coverage accepts.
COVERAGE_MIN ?= 75
COVERAGE_REPORT := $(BUILD)/coverage
# Lints the GitHub workflows for security problems; pinned, so CI and every machine run the same checks.
ZIZMOR := pipx run zizmor==1.31.1
# SwiftLint, for what swift-format does not check (complexity, length, likely bugs); see .swiftlint.yml. The release's
# own macOS binary, pinned by version and checked against the SHA-256 of its download, into BUILD, as speexdsp is.
SWIFTLINT_VERSION := 0.65.1
SWIFTLINT_SHA256 := c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0
SWIFTLINT := $(BUILD)/swiftlint/$(SWIFTLINT_VERSION)/swiftlint
# Every build goes through it: a single warning, from any tool, fails the build.
STRICT := scripts/no-warnings.sh
# Runs the tests under a pseudo-terminal, so their progress is printed as it happens: into a pipe, such as CI's log, it
# is buffered, and a run that hangs shows nothing of the tests since the last flush.
UNBUFFERED := script -q /dev/null
# Fails the run, loudly, when a test runs past TEST_SECONDS, or past the limit of a tag such as .timeout60s on it or its
# suite: see scripts/test-timeouts. It prints each test as it ends, numbered, as "[12/578] ✔ Suite/test() (9.1 s)", in
# place of swift test's own lines, which -q leaves out but for the issues and the run's summary.
TEST_SECONDS ?= 15
TIMED := scripts/test-timeouts --seconds $(TEST_SECONDS)

all: $(TOOLS)

# Everything: the tools and the app, which needs Xcode (see APP). Phony, as build is also the build folder.
build: $(TOOLS) $(APP)

# make totalrecall or make transcribe builds just that one.
totalrecall transcribe: %: $(BIN)/%

# Each tool from the release build, copied into BIN.
$(BIN)/totalrecall: $(SOURCES) $(BUILD)/TotalRecall/Info.plist $(SPEEXDSP)/lib/libspeexdsp.a
	$(STRICT) swift build $(SWIFTPM) -c release --product totalrecall $(call INFO_PLIST,TotalRecall)
	mkdir -p $(BIN)
	cp "$$(swift build $(SWIFTPM) -c release --show-bin-path)/totalrecall" $@
	$(SIGN)

# transcribe does not use speexdsp, but SwiftPM looks for its pkg-config file while loading the package, and warns when
# it is missing; under make -j, that would race speexdsp's build.
$(BIN)/transcribe: $(SOURCES) $(SPEAKER_MODEL_FILES) $(BUILD)/Transcribe/Info.plist $(SPEEXDSP)/lib/libspeexdsp.a
	$(STRICT) swift build $(SWIFTPM) -c release --product transcribe $(call INFO_PLIST,Transcribe) $(SPEAKER_MODEL_SECTIONS)
	mkdir -p $(BIN)
	cp "$$(swift build $(SWIFTPM) -c release --show-bin-path)/transcribe" $@
	$(SIGN)

# The app has the speaker models built in too, for --identify-speakers; the version is in the bundle's Info.plist.
build-app: $(APP)

$(APP): $(SOURCES) $(SPEAKER_MODEL_FILES) $(APP_RESOURCES) $(BUILD)/TotalRecallApp/Info.plist $(SPEEXDSP)/lib/libspeexdsp.a
	$(STRICT) swift build $(SWIFTPM) -c release --product TotalRecallApp $(SPEAKER_MODEL_SECTIONS)
	mkdir -p $@/Contents/MacOS $@/Contents/Resources
	cp "$$(swift build $(SWIFTPM) -c release --show-bin-path)/TotalRecallApp" $@/Contents/MacOS/TotalRecall
	cp $(BUILD)/TotalRecallApp/Info.plist $@/Contents/Info.plist
	xcrun actool Resources/Assets.xcassets Resources/AppIcon.icon --compile $@/Contents/Resources \
		--platform macosx --minimum-deployment-target $(MACOS_MIN) --app-icon AppIcon \
		--output-partial-info-plist $(BUILD)/TotalRecallApp/assets.plist > /dev/null
	codesign --force --sign "$(or $(CODESIGN_IDENTITY),-)" --identifier local.totalrecall.app $@
	touch $@

# Only the library, its headers and its pkg-config file, with warnings as errors: speexdsp's own test programs have
# warnings of their own. lt_cv_apple_cc_single_mod=no skips libtool's check of -single_module, which ld warns is obsolete.
$(SPEEXDSP)/lib/libspeexdsp.a:
	mkdir -p $(SPEEXDSP)/src
	curl -fsSL -o $(SPEEXDSP)/src.tar.gz $(SPEEXDSP_URL)
	echo "$(SPEEXDSP_SHA256)  $(SPEEXDSP)/src.tar.gz" | shasum -a 256 -c -
	tar -xzf $(SPEEXDSP)/src.tar.gz -C $(SPEEXDSP)/src --strip-components 1
	$(STRICT) sh -c 'cd $(SPEEXDSP)/src \
		&& ./configure --quiet --disable-shared --enable-static --prefix=$(SPEEXDSP) \
			CFLAGS="$(SPEEXDSP_CFLAGS)" lt_cv_apple_cc_single_mod=no \
		&& $(MAKE) --quiet -C libspeexdsp CFLAGS="$(SPEEXDSP_CFLAGS) -Werror" install-libLTLIBRARIES \
		&& $(MAKE) --quiet -C include install && $(MAKE) --quiet install-pkgconfigDATA'

# Each tool's Info.plist, with BUILD_VERSION. Written afresh whenever the sources or the build change, as the tools are
# then rebuilt, so a local build carries the time it was made.
$(BUILD)/%/Info.plist: Sources/%/Info.plist $(SOURCES) VERSION Makefile
	mkdir -p $(dir $@)
	cp $< $@
	plutil -replace CFBundleShortVersionString -string "$(BUILD_VERSION)" $@

# Both tools and the README, and the app, as published by .github/workflows/release.yml.
release: $(RELEASE) $(RELEASE_APP)

$(RELEASE): $(TOOLS) README.md
	tar -czf $@ -C $(BIN) totalrecall transcribe -C $(CURDIR) README.md
	cd $(dir $@) && shasum -a 256 $(notdir $@) > $(notdir $@).sha256

$(RELEASE_APP): $(APP)
	ditto -c -k --keepParent $(APP) $@
	cd $(dir $@) && shasum -a 256 $(notdir $@) > $(notdir $@).sha256

# Unit and end-to-end tests, the latter against the release builds; run a subset with: make test TESTS=RecorderTests
# Tests that need the BlackHole test devices, ffmpeg or speech recognition fail without them; only on GitHub's
# machines are the tests that transcribe skipped.
# MallocScribble overwrites memory the moment it is freed, so whatever is still read after, such as weights Core ML
# reads when it plans a model again, comes out wrong in the tests rather than now and then in a long recording.
test: $(TOOLS) $(SPEEXDSP)/lib/libspeexdsp.a $(if $(TESTS),,test-scripts)
	$(STRICT) swift build $(SWIFTPM) --build-tests
	MallocScribble=1 $(UNBUFFERED) $(TIMED) swift test -q $(SWIFTPM) --skip-build $(if $(TESTS),--filter '$(TESTS)') </dev/null

# The tests COPIES times at once, on one build, as make test runs them, such as to find a test that fails now and then:
# make test-parallel COPIES=3 TESTS=RecordingTests. The recording tests record on made-up hardware (AUDIO_TESTS=virtual,
# see Tests/IntegrationTests/Support/AudioRig.swift), which any number share; the Mac's cores are shared out between
# the copies. Each copy's recordings, logs and output go in build/test-results/copy-N; it says which copies failed.
COPIES ?= 2
test-parallel: $(TOOLS) $(SPEEXDSP)/lib/libspeexdsp.a
	$(STRICT) swift build $(SWIFTPM) --build-tests
	@width=$$(( $$(sysctl -n hw.ncpu) / $(COPIES) )); pids=; \
	for copy in $$(seq $(COPIES)); do \
		results=$(CURDIR)/$(BUILD)/test-results/copy-$$copy; rm -rf $$results; mkdir -p $$results; \
		AUDIO_TESTS=virtual RESULTS=$$results MallocScribble=1 scripts/test-timeouts --seconds $(TEST_SECONDS) \
			--width $$width swift test $(SWIFTPM) --skip-build --ignore-lock $(if $(TESTS),--filter '$(TESTS)') \
			</dev/null >$$results/output.txt 2>&1 & pids="$$pids $$!"; \
	done; \
	echo "running $(COPIES) copies of the tests; each writes build/test-results/copy-N/output.txt"; \
	failed=0; copy=0; \
	for pid in $$pids; do \
		copy=$$((copy + 1)); \
		if wait $$pid; then echo "copy $$copy passed"; \
		else echo "copy $$copy failed: see $(BUILD)/test-results/copy-$$copy/output.txt"; failed=1; fi; \
	done; \
	exit $$failed

# The tests of scripts/, such as record-meetings, with stand-ins for the tools it runs. Silent unless one fails: the
# scripts and the stand-ins print as they would for real, which says nothing when the tests pass.
test-scripts:
	@output=$$(python3 -m unittest discover --start-directory Tests/Scripts 2>&1) || { echo "$$output"; exit 1; }

# The tests again, on the build instrumented for coverage; fails below COVERAGE_MIN. Takes TESTS like make test. The
# recording tests run on the Mac's own audio, as on CI, unless AUDIO_TESTS says otherwise, so the captures count.
coverage: coverage-build $(if $(TESTS),,test-scripts)
	AUDIO_TESTS=$${AUDIO_TESTS:-real} COVERAGE_MIN=$(COVERAGE_MIN) COVERAGE_REPORT=$(COVERAGE_REPORT) scripts/coverage.sh "$$($(MAKE) -s coverage-bin)" \
		$(UNBUFFERED) $(TIMED) swift test -q --skip-build $(COVERAGE_FLAGS) $(if $(TESTS),--filter '$(TESTS)') </dev/null

coverage-build: $(SOURCES) $(SPEAKER_MODEL_FILES) $(BUILD)/TotalRecall/Info.plist $(SPEEXDSP)/lib/libspeexdsp.a
	$(STRICT) swift build --build-tests $(COVERAGE_FLAGS)

# Where coverage-build puts the tools, which CI grants the audio permissions to.
coverage-bin:
	@swift build $(COVERAGE_FLAGS) --show-bin-path

format:
	swift format --recursive --in-place Package.swift Sources Tests

lint: $(SWIFTLINT)
	swift format lint --recursive --strict Package.swift Sources Tests
	$(SWIFTLINT) lint --strict --quiet
	$(ZIZMOR) .github/workflows

$(SWIFTLINT):
	mkdir -p $(dir $@)
	curl -fsSL -o $(dir $@)portable_swiftlint.zip \
		https://github.com/realm/SwiftLint/releases/download/$(SWIFTLINT_VERSION)/portable_swiftlint.zip
	echo "$(SWIFTLINT_SHA256)  $(dir $@)portable_swiftlint.zip" | shasum -a 256 -c -
	unzip -o -q $(dir $@)portable_swiftlint.zip swiftlint -d $(dir $@)
	touch $@

# Copies, not symlinks, so the installed tools outlive make clean and a rebuild. install replaces the file, or a symlink
# left by an older make install, instead of writing through it.
install: $(TOOLS)
	mkdir -p $(PREFIX)/bin
	install -m 755 $(TOOLS) $(PREFIX)/bin/

install-app: $(APP)
	mkdir -p $(APP_DIR)
	ditto $(APP) $(APP_DIR)/TotalRecall.app

clean:
	rm -rf $(BUILD)

.PHONY: all build build-app totalrecall transcribe release test test-parallel test-scripts coverage coverage-build coverage-bin format lint install install-app clean
