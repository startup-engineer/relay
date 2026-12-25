use std::{path::Path, process::Command};
pub fn reference_bytes(name: &str) -> Vec<u8> {
    let exe = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target")
        .join(format!("{name}-{}", std::process::id()));
    std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
    let mut compile = Command::new("c++");
    compile.arg("-std=c++17");
    if matches!(name, "session" | "project") {
        compile.args([
            "-fobjc-arc",
            &format!("tests/{name}.mm"),
            "../Sources/Controls/RelayControls.mm",
        ]);
        for framework in [
            "Cocoa",
            "QuartzCore",
            "UniformTypeIdentifiers",
            "AVFoundation",
            "AudioToolbox",
            "CoreAudioKit",
            "CoreMIDI",
            "CoreAudio",
        ] {
            compile.args(["-framework", framework]);
        }
    } else if matches!(name, "loop" | "mixer") {
        compile.args([
            "-fobjc-arc",
            &format!("tests/{name}.mm"),
            "-framework",
            "Foundation",
            "-framework",
            "AudioToolbox",
        ]);
    } else {
        compile.arg(format!("tests/{name}.cpp"));
    }
    // Make provides the production archive. Direct cargo test runs build
    // the same bridge in its own target directory, outside the test lock.
    let archive = std::env::var_os("RELAY_LIVE_LIB").unwrap_or_else(|| {
        let status = Command::new(env!("CARGO"))
            .args([
                "build",
                "--manifest-path",
                "live/Cargo.toml",
                "--release",
                "--locked",
                "--offline",
                "--target-dir",
                "live/target",
            ])
            .status()
            .unwrap();
        assert!(status.success());
        "live/target/release/librelay_live.a".into()
    });
    compile.arg(archive);
    if cfg!(target_os = "macos") {
        compile.args(["-framework", "AudioToolbox", "-framework", "CoreFoundation"]);
    } else if cfg!(target_os = "linux") {
        compile.args(["-ldl", "-lpthread", "-lm"]);
    }
    let status = compile.arg("-o").arg(&exe).status().unwrap();
    assert!(status.success());
    let output = Command::new(&exe).output().unwrap();
    std::fs::remove_file(&exe).unwrap();
    assert!(
        output.status.success(),
        "native {name} probe failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    output.stdout
}

#[allow(dead_code)]
pub fn reference(name: &str) -> String {
    String::from_utf8(reference_bytes(name)).unwrap()
}
