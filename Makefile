CXX := xcrun clang++
FLAGS := -std=c++17 -O2 -fobjc-arc -Wall -framework Cocoa -framework QuartzCore -framework UniformTypeIdentifiers -framework AudioToolbox -framework CoreMIDI -framework CoreAudio
build/relay: Sources/Relay/main.mm Sources/Relay/SliceEditor.mm Sources/Relay/PianoRoll.mm Sources/Relay/Playhead.mm Sources/Relay/SequenceControl.mm Sources/Relay/Sampler.h Sources/Relay/Capture.h Sources/Relay/Scheduler.h Sources/Relay/Instrument.h Sources/Relay/Midi.h Sources/Relay/Engine.h Sources/Relay/Project.h Sources/Relay/Clip.h Sources/Relay/ClipDocument.h Sources/Relay/Transport.h Sources/Relay/BeatClock.h Sources/Relay/Desktop.mm Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@
test: build/clip-test build/sampler-test build/concurrency-test build/midi-test build/relay build/project-test build/engine-test
	./build/clip-test
	./build/sampler-test
	./build/concurrency-test
	./build/midi-test
	python3 tests/engine.py
	./build/project-test
	python3 tests/check.py
run: build/relay
	./relay open Serum2
.PHONY: test run

build/project-test: tests/project.mm Sources/Relay/Project.h Sources/Relay/Clip.h Sources/Relay/ClipDocument.h Sources/Relay/Transport.h Sources/Relay/BeatClock.h
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@

build/engine-test: tests/engine.mm build/relay
	$(CXX) $(FLAGS) $< -o $@

app: build/relay Sources/Relay/Info.plist
	mkdir -p Relay.app/Contents/MacOS
	cp Sources/Relay/Info.plist Relay.app/Contents/Info.plist
	cp build/relay Relay.app/Contents/MacOS/Relay
	codesign --force --sign - Relay.app
.PHONY: app

build/midi-test: tests/midi.cpp Sources/Relay/Midi.h Sources/Relay/Scheduler.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@

build/concurrency-test: tests/concurrency.cpp Sources/Relay/Capture.h Sources/Relay/Midi.h Sources/Relay/Scheduler.h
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
	$(CXX) $(FLAGS) $< -o $@

build/clip-test: tests/clip.cpp Sources/Relay/Clip.h Sources/Relay/Transport.h Sources/Relay/BeatClock.h Sources/Relay/Sampler.h
	@mkdir -p build
	$(CXX) -std=c++17 -O2 -Wall $< -o $@
