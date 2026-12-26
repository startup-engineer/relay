CXX := xcrun clang++
FLAGS := -std=c++17 -O2 -fobjc-arc -Wall -framework Cocoa -framework CoreText -framework QuartzCore -framework UniformTypeIdentifiers -framework AudioToolbox -framework CoreAudioKit -framework CoreMIDI -framework CoreAudio -framework AVFoundation
CONTROLS := Sources/Controls/RelayControls.mm
HOST_SOURCES := $(CONTROLS) Sources/Controls/RelayControls.h $(wildcard Sources/Relay/*.h Sources/Relay/*.mm)

ifneq ($(filter-out rust,$(ENGINE)),)
$(error Relay only supports the Rust engine. Remove the ENGINE override)
endif
APP_HOST := build/live-relay
LIVE_LIB := rust/live/target/release/librelay_live.a
BENCH := build/benchmark

CARGO ?= cargo
# Finder and non-login shells may lack the locally installed Rust toolchain.
ifeq ($(shell command -v cargo),)
ifneq ($(wildcard rust/.toolchain/cargo/bin/cargo),)
export CARGO_HOME := $(CURDIR)/rust/.toolchain/cargo
export RUSTUP_HOME := $(CURDIR)/rust/.toolchain/rustup
export PATH := $(CARGO_HOME)/bin:$(PATH)
CARGO := rust/.toolchain/cargo/bin/cargo
endif
endif

.PHONY: instances
instances: $(APP_HOST) build/RelayChooser
	python3 tools/package.py $(APP_HOST) --instances

.PHONY: desktop
desktop: $(APP_HOST)

# Cargo checks its own inputs. Relink only if the archive changes.
.PHONY: live-lib FORCE
live-lib: $(LIVE_LIB)
$(LIVE_LIB): FORCE
	$(CARGO) build --manifest-path rust/live/Cargo.toml --offline --locked --release

$(APP_HOST): Sources/Relay/main.mm $(HOST_SOURCES) $(LIVE_LIB) Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

build/live-clip build/live-midi build/live-sampler build/live-concurrency: build/live-%: tests/%.cpp $(HOST_SOURCES) $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(LIVE_LIB) -o $@

build/desktop-clicks: tests/create-menu.mm tests/edit-keys.mm tests/resize.mm tests/navigation-keys.mm

build/live-control: tests/audio-drop.mm tests/track-history.mm tests/automation-control.mm tests/recording-control.mm tests/warp-control.mm

build/live-%: tests/%.mm $(HOST_SOURCES) $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

build/sample-file-test: tests/sample-file.mm $(HOST_SOURCES) $(LIVE_LIB) Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

build/benchmark build/lane-redraw build/desktop-clicks build/arrangement-edits: build/%: tests/%.mm $(HOST_SOURCES) $(LIVE_LIB) Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

.PHONY: test test-all test-core test-desktop test-rust test-live test-live-regions run
test-all: test test-instances
.PHONY: test-instances
test-instances: $(APP_HOST)
	python3 tests/instances.py
test: test-core test-desktop $(APP_HOST)
	python3 tests/cli.py
ifeq ($(RELAY_NO_HOST),1)
	@echo "Skipping standalone AU host tests (RELAY_NO_HOST=1)"
else
	python3 tests/check.py
endif

test-core: test-rust test-live build/paint-test build/waveform-test build/stream-media build/stream-wave
	./build/stream-media
	./build/stream-wave
	./build/waveform-test
	./build/paint-test

test-live: build/live-offline-render build/live-audio-input build/live-effect build/live-automation-au build/live-clip build/live-project build/live-ranges build/live-midi build/live-engine build/live-sampler build/live-control build/live-concurrency test-live-regions
	$(CARGO) test --manifest-path rust/live-midi/Cargo.toml --offline --locked --release
	$(CARGO) test --manifest-path rust/live-au/Cargo.toml --offline --locked --release
	$(CARGO) test --manifest-path rust/live/Cargo.toml --offline --locked --release
	python3 tests/engine.py build/live-engine
	./build/live-offline-render
	./build/live-audio-input
	./build/live-effect
	./build/live-automation-au
	./build/live-clip
	./build/live-project
	./build/live-ranges
	./build/live-midi
	./build/live-sampler
	python3 tests/sampler_parity.py
	./build/live-concurrency
	./build/live-control

test-desktop: build/desktop-clicks
	./build/desktop-clicks

test-live-regions: build/live-regions
	./build/live-regions

test-rust: $(LIVE_LIB)
	RELAY_LIVE_LIB="$(abspath $(LIVE_LIB))" $(CARGO) test --manifest-path rust/Cargo.toml --offline --locked --release
ifdef RELAY_TEST_PROJECT
	RELAY_LIVE_LIB="$(abspath $(LIVE_LIB))" $(CARGO) test --manifest-path rust/Cargo.toml --offline --locked --release --test project -- --ignored --nocapture
endif

run: $(APP_HOST)
	./relay open Serum2

build/RelayChooser: Sources/Chooser/main.mm
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall -fobjc-arc -framework Cocoa -framework UniformTypeIdentifiers $< -o $@

app: $(APP_HOST) build/RelayChooser Sources/Relay/Info.plist Sources/Chooser/Info.plist
	python3 tools/package.py $(APP_HOST)

local-signing: build/RelayChooser
	python3 tools/local-signing.py

test-signing: $(APP_HOST) build/live-engine build/RelayChooser
	python3 tests/signing.py
.PHONY: app local-signing test-signing

sanitize: undefined-check thread-check address-check
undefined-check: $(LIVE_LIB)
	@mkdir -p build
	$(CXX) -std=c++17 -O1 -g -fsanitize=undefined -fno-sanitize-recover=all tests/midi.cpp $(LIVE_LIB) -framework AudioToolbox -o build/midi-ubsan
	./build/midi-ubsan
address-check: $(LIVE_LIB)
	@mkdir -p build
	$(CXX) -std=c++17 -O1 -g -fsanitize=address,undefined tests/midi.cpp $(LIVE_LIB) -framework AudioToolbox -o build/midi-asan
	python3 tests/sanitizer.py address
thread-check: $(LIVE_LIB)
	@mkdir -p build
	$(CXX) -std=c++17 -O1 -g -fsanitize=thread tests/concurrency.cpp $(LIVE_LIB) -framework AudioToolbox -o build/concurrency-tsan
	python3 tests/sanitizer.py thread
.PHONY: sanitize undefined-check address-check thread-check

.PHONY: benchmark benchmark-arrangement
benchmark-arrangement: build/arrangement-edits
	./build/arrangement-edits
benchmark: $(BENCH)
	./$(BENCH)

.PHONY: compare
compare: $(BENCH)
	@test -n "$(BASELINE)" || (echo "Provide BASELINE=path/to/saved/benchmark"; exit 1)
	python3 tests/compare.py --candidate "$(BENCH)" "$(BASELINE)" $(PLUGINS)

build/waveform-test: tests/waveform.cpp Sources/Relay/Waveform.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@

build/stream-media build/stream-wave: build/%: tests/%.mm $(HOST_SOURCES)
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@

build/paint-test: tests/paint.mm Sources/Relay/StreamWaveform.h Sources/Relay/StereoPath.mm Sources/Relay/Waveform.h Sources/Relay/SampleData.h
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@

build/test-live-au: tests/live-au.cpp Sources/Relay/LiveAU.h $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(LIVE_LIB) -o $@

.PHONY: test-live-au
test-live-au: build/test-live-au
	./build/test-live-au

.PHONY: test-coremidi
test-coremidi: build/live-coremidi
	./build/live-coremidi
