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
            "AudioToolbox",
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
