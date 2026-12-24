# Run from the checkout root with make -f tools/controls/Makefile
CXX := xcrun clang++
FLAGS := -std=c++17 -Wall -fobjc-arc -framework Cocoa -framework AudioToolbox
REFERENCE ?= .local/checkpoints/controls-reference.html
preview: build/controls-preview build/reference.png
	build/controls-preview
build/controls-preview: tools/controls/Preview.mm Sources/Relay/StereoPath.mm Sources/Controls/RelayControls.h Sources/Controls/RelayControls.mm
	@mkdir -p build
	$(CXX) $(FLAGS) -ISources/Controls $< Sources/Controls/RelayControls.mm -o $@
build/reference.png: tools/controls/reference.py tools/controls/Reference.mm $(REFERENCE)
	@mkdir -p build
	python3 $< "$(REFERENCE)" > build/reference.html
	$(CXX) $(FLAGS) -framework WebKit tools/controls/Reference.mm -o build/controls-reference
	build/controls-reference
.PHONY: preview
