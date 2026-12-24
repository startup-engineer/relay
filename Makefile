CXX := xcrun clang++
FLAGS := -std=c++17 -O2 -fobjc-arc -Wall -framework Cocoa -framework AudioToolbox -framework CoreMIDI -framework CoreAudio
build/relay: Sources/Relay/main.mm Makefile
	@mkdir -p build
	$(CXX) $(FLAGS) $< -o $@
test: build/relay
	python3 tests/check.py
run: build/relay
	./relay open Serum2
.PHONY: test run
