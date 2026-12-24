CXX := xcrun clang++
FLAGS := -std=c++17 -O2 -fobjc-arc -Wall -framework Cocoa -framework QuartzCore -framework UniformTypeIdentifiers -framework AudioToolbox -framework CoreMIDI -framework CoreAudio
CONTROLS := Sources/Controls/RelayControls.mm
HOST_SOURCES := $(CONTROLS) Sources/Controls/RelayControls.h $(wildcard Sources/Relay/*.h Sources/Relay/*.mm)
build/relay: Sources/Relay/main.mm $(HOST_SOURCES) Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@
test-core: build/paint-test build/waveform-test build/clip-test build/sampler-test build/concurrency-test build/midi-test build/relay build/project-test build/engine-test
	./build/waveform-test
	./build/paint-test
	./build/clip-test
	./build/sampler-test
	./build/concurrency-test
	./build/midi-test
	python3 tests/engine.py
	./build/project-test

test: test-core build/control-test
	./build/control-test
	python3 tests/cli.py
ifeq ($(RELAY_NO_HOST),1)
	@echo "Skipping standalone AU host tests (RELAY_NO_HOST=1)"
else
	python3 tests/check.py
endif

build/control-test: tests/control.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

.PHONY: test-all test-desktop test-rust
test-all: test test-desktop test-rust

test-desktop: build/desktop-clicks
	./build/desktop-clicks

test-rust:
	cargo test --manifest-path rust/Cargo.toml --offline --locked --release
ifdef RELAY_TEST_PROJECT
	cargo test --manifest-path rust/Cargo.toml --offline --locked --release --test project -- --ignored --nocapture
endif

run: build/relay
	./relay open Serum2
.PHONY: test test-core run

build/project-test: tests/project.mm Sources/Relay/Project.h Sources/Relay/Clip.h Sources/Relay/ClipDocument.h Sources/Relay/Transport.h Sources/Relay/BeatClock.h
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@

build/engine-test: tests/engine.mm build/relay
	$(CXX) $(FLAGS) $< $(CONTROLS) -o $@

build/RelayChooser: Sources/Chooser/main.mm
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall -fobjc-arc -framework Cocoa -framework UniformTypeIdentifiers $< -o $@

CHOOSER := Relay.app/Contents/Helpers/RelayChooser.app
APP_HOST := build/relay
ifeq ($(ENGINE),rust)
APP_HOST := build/live-relay
endif
app: $(APP_HOST) build/RelayChooser Sources/Relay/Info.plist Sources/Chooser/Info.plist
	mkdir -p Relay.app/Contents/MacOS
	cp Sources/Relay/Info.plist Relay.app/Contents/Info.plist
	cp $(APP_HOST) Relay.app/Contents/MacOS/Relay
	mkdir -p $(CHOOSER)/Contents/MacOS
	cp Sources/Chooser/Info.plist $(CHOOSER)/Contents/Info.plist
	cp build/RelayChooser $(CHOOSER)/Contents/MacOS/RelayChooser
	codesign --force --sign - $(CHOOSER)
	codesign --force --sign - Relay.app
.PHONY: app

build/midi-test: tests/midi.cpp Sources/Relay/Midi.h Sources/Relay/Scheduler.h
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
benchmark: build/benchmark
	./build/benchmark

.PHONY: compare
compare: build/benchmark
	@test -n "$(BASELINE)" || (echo "Provide BASELINE=path/to/saved/benchmark"; exit 1)
	python3 tests/compare.py "$(BASELINE)" $(PLUGINS)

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
.PHONY: live-lib test-live
live-lib:
	cargo build --manifest-path rust/live/Cargo.toml --offline --locked --release

build/live-%: tests/%.mm $(HOST_SOURCES) live-lib
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

build/live-relay: Sources/Relay/main.mm $(HOST_SOURCES) live-lib
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(CONTROLS) $(LIVE_LIB) -o $@

test-live: build/sampler-test build/live-midi build/live-engine build/live-relay build/live-sampler build/live-control build/live-desktop-clicks build/live-concurrency
	cargo test --manifest-path rust/live-midi/Cargo.toml --offline --locked --release
	cargo test --manifest-path rust/live-au/Cargo.toml --offline --locked --release
	cargo test --manifest-path rust/live/Cargo.toml --offline --locked --release
	python3 tests/engine.py build/live-engine
	./build/live-midi
	./build/live-sampler
	python3 tests/sampler_parity.py
	./build/live-concurrency
	./build/live-control
	./build/live-desktop-clicks

build/test-live-au: tests/live-au.cpp Sources/Relay/LiveAU.h live-lib
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(LIVE_LIB) -o $@

.PHONY: test-live-au
test-live-au: build/test-live-au
	./build/test-live-au

build/live-midi build/live-sampler build/live-concurrency: build/live-%: tests/%.cpp $(HOST_SOURCES) live-lib
	@mkdir -p build
	$(CXX) $(LIVE_FLAGS) $< $(LIVE_LIB) -o $@
