# Relay controls preview

This is a separate AppKit target. It never opens an audio device, loads plug-ins, modifies a project or connects to an active session.

Run `make -f tools/controls/Makefile preview REFERENCE=/path/to/relay-track-controls.html` from the repository root on macOS. Supply the trusted Industrial hardware design study. The reference renderer uses WebKit with the study's desktop CSS and transport icons, arranged into a narrow comparison column. The other column is an offscreen window of native controls. Both use fixed example states rather than the live mixer. The native column keeps the raised buttons, omits internal row dividers and uses continuous stereo bars.

The preview tests button actions and fader endpoints and writes the comparison to `build/controls.png`. To add a borderless waveform study, run `build/controls-preview "/path/to/a.relayproject"` with a local project whose first two tracks are samples. It draws the first source twice and the second once for visual comparison only. It does not model the project's sequence. Keep local inputs and rendered images out of Git.

Button frames in the library specify the visible face. Account for transparent margins in the parent, use a flipped view, bind selection groups to the owning controller and translate the dB and pan values at the mixer boundary. The desktop links the same controls. Check physical interaction, keyboard navigation, accessibility and backing-scale transitions on the target Mac.
