CXX := xcrun clang++
FLAGS := -std=c++17 -O2 -fobjc-arc -Wall -framework Cocoa -framework CoreText -framework QuartzCore -framework UniformTypeIdentifiers -framework AudioToolbox -framework CoreMIDI -framework CoreAudio
CONTROLS := Sources/Controls/RelayControls.mm
HOST_SOURCES := $(CONTROLS) Sources/Controls/RelayControls.h $(wildcard Sources/Relay/*.h Sources/Relay/*.mm)

ENGINE ?= rust
ifeq ($(ENGINE),rust)
APP_HOST := build/live-relay
BENCH := build/live-benchmark
DESKTOP_TEST := test-live-desktop
ENGINE_TESTS := test-live test-rust
else ifeq ($(ENGINE),native)
APP_HOST := build/relay
BENCH := build/benchmark
DESKTOP_TEST := test-native-desktop
ENGINE_TESTS := test-native
else
$(error ENGINE must be rust or native)
endif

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

.PHONY: desktop
desktop: $(APP_HOST)

build/relay: Sources/Relay/main.mm $(HOST_SOURCES) Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

.PHONY: test-common test-native test-native-desktop test-live-desktop
test-common: build/paint-test build/waveform-test build/clip-test build/project-test
	./build/waveform-test
	./build/paint-test
	./build/clip-test
	./build/project-test

test-core: test-common build/sampler-test build/concurrency-test build/midi-test build/engine-test
	./build/sampler-test
	./build/concurrency-test
	./build/midi-test
	python3 tests/engine.py

test-native: test-core test-native-desktop build/control-test build/ranges-test
	./build/ranges-test
	./build/control-test

test: test-common $(ENGINE_TESTS)
	python3 tests/cli.py
ifeq ($(RELAY_NO_HOST),1)
	@echo "Skipping standalone AU host tests (RELAY_NO_HOST=1)"
else
	python3 tests/check.py
endif

build/control-test: tests/control.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

.PHONY: test-all test-desktop test-rust
test-all: test test-native test-live test-rust

test-desktop: $(DESKTOP_TEST)

test-native-desktop: build/desktop-clicks
	./build/desktop-clicks

test-rust:
	$(CARGO) test --manifest-path rust/Cargo.toml --offline --locked --release
ifdef RELAY_TEST_PROJECT
	RELAY_TEST_DESKTOP="$(abspath build/live-project-render)" $(CARGO) test --manifest-path rust/Cargo.toml --offline --locked --release --test project -- --ignored --nocapture
endif

run: build/relay
	./relay open Serum2
.PHONY: test test-core run

build/ranges-test: Sources/Relay/ArrangementRange.h
build/project-test build/ranges-test: build/%-test: tests/%.mm Sources/Relay/TrackColors.h Sources/Relay/Project.h Sources/Relay/Clip.h Sources/Relay/ClipDocument.h Sources/Relay/Transport.h Sources/Relay/BeatClock.h
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@

build/engine-test: tests/engine.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

build/RelayChooser: Sources/Chooser/main.mm
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall -fobjc-arc -framework Cocoa -framework UniformTypeIdentifiers $< -o $@

app: $(APP_HOST) build/RelayChooser Sources/Relay/Info.plist Sources/Chooser/Info.plist
	python3 tools/package.py $(APP_HOST)

local-signing: build/RelayChooser
	python3 tools/local-signing.py

test-signing: build/live-relay build/relay build/RelayChooser
	python3 tests/signing.py
.PHONY: app local-signing test-signing

build/midi-test: tests/midi.cpp Sources/Relay/MidiSources.h Sources/Relay/Midi.h Sources/Relay/Scheduler.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@

build/concurrency-test: tests/concurrency.cpp Sources/Relay/RenderAccess.h Sources/Relay/Capture.h Sources/Relay/Midi.h Sources/Relay/Scheduler.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@

sanitize: undefined-check thread-check address-check
undefined-check:
	@mkdir -p build
	$(CXX) -std=c++17 -O1 -g -fsanitize=undefined -fno-sanitize-recover=all tests/midi.cpp -o build/midi-ubsan
	./build/midi-ubsan
address-check:
	@mkdir -p build
	$(CXX) -std=c++17 -O1 -g -fsanitize=address,undefined tests/midi.cpp -o build/midi-asan
	python3 tests/sanitizer.py address
thread-check:
	@mkdir -p build
	$(CXX) -std=c++17 -O1 -g -fsanitize=thread tests/concurrency.cpp -o build/concurrency-tsan
	python3 tests/sanitizer.py thread
.PHONY: sanitize undefined-check address-check thread-check

build/sampler-test: tests/sampler.cpp Sources/Relay/Sampler.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@

build/sample-file-test: tests/sample-file.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

build/clip-test: tests/clip.cpp Sources/Relay/Timeline.h Sources/Relay/Clip.h Sources/Relay/Transport.h Sources/Relay/BeatClock.h Sources/Relay/Sampler.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@

build/benchmark: tests/benchmark.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

.PHONY: benchmark
benchmark: $(BENCH)
	./$(BENCH)

.PHONY: compare
compare: $(BENCH)
	@test -n "$(BASELINE)" || (echo "Provide BASELINE=path/to/saved/benchmark"; exit 1)
	python3 tests/compare.py --candidate "$(BENCH)" "$(BASELINE)" $(PLUGINS)

build/waveform-test: tests/waveform.cpp Sources/Relay/Waveform.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@

build/lane-redraw: tests/lane-redraw.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

build/desktop-clicks: tests/desktop-clicks.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

build/paint-test: tests/paint.mm Sources/Relay/StereoPath.mm Sources/Relay/Waveform.h Sources/Relay/SampleData.h
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@

LIVE_LIB := rust/live/target/release/librelay_live.a
LIVE_FLAGS := $(FLAGS) -DRELAY_RUST
.PHONY: live-lib test-live FORCE
live-lib: $(LIVE_LIB)

# Cargo checks its own inputs. Relink only if the archive changes.
$(LIVE_LIB): FORCE
	$(CARGO) build --manifest-path rust/live/Cargo.toml --offline --locked --release

build/live-%: tests/%.mm $(HOST_SOURCES) $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

ifdef RELAY_TEST_PROJECT
test-rust: build/live-project-render
endif

build/live-project-render: rust/tests/project.mm $(HOST_SOURCES) $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

build/live-relay: Sources/Relay/main.mm $(HOST_SOURCES) $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

test-live: build/live-clip build/live-project build/live-ranges build/sampler-test build/live-midi build/live-engine build/live-relay build/live-sampler build/live-control test-live-desktop build/live-concurrency
	$(CARGO) test --manifest-path rust/live-midi/Cargo.toml --offline --locked --release
	$(CARGO) test --manifest-path rust/live-au/Cargo.toml --offline --locked --release
	$(CARGO) test --manifest-path rust/live/Cargo.toml --offline --locked --release
	python3 tests/engine.py build/live-engine
	./build/live-clip
	./build/live-project
	./build/live-ranges
	./build/live-midi
	./build/live-sampler
	python3 tests/sampler_parity.py
	./build/live-concurrency
	./build/live-control

test-live-desktop: build/live-desktop-clicks
	./build/live-desktop-clicks

build/test-live-au: tests/live-au.cpp Sources/Relay/LiveAU.h $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(LIVE_LIB) -o $@

.PHONY: test-live-au
test-live-au: build/test-live-au
	./build/test-live-au

build/live-clip build/live-midi build/live-sampler build/live-concurrency: build/live-%: tests/%.cpp $(HOST_SOURCES) $(LIVE_LIB)
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(LIVE_LIB) -o $@

.PHONY: test-coremidi
test-coremidi: build/live-coremidi
	./build/live-coremidi

build/regions: tests/regions.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@
test-native: test-native-regions
test-live: test-live-regions
.PHONY: test-native-regions test-live-regions
test-native-regions: build/regions
	./build/regions
test-live-regions: build/live-regions
	./build/live-regions
