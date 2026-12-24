CXX := xcrun clang++
FLAGS := -std=c++17 -O2 -fobjc-arc -Wall -framework Cocoa -framework UniformTypeIdentifiers -framework AudioToolbox -framework CoreMIDI -framework CoreAudio
build/relay: Sources/Relay/main.mm Sources/Relay/Scheduler.h Sources/Relay/Instrument.h Sources/Relay/Midi.h Sources/Relay/Engine.h Sources/Relay/Project.h Sources/Relay/Desktop.mm Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@
test: build/midi-test build/relay build/project-test build/engine-test
	./build/midi-test
	python3 tests/engine.py
	./build/project-test
	python3 tests/check.py
run: build/relay
	./relay open Serum2
.PHONY: test run

build/project-test: tests/project.mm Sources/Relay/Project.h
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
