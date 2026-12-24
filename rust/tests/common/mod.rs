use std::{path::Path, process::Command};
pub fn reference(name: &str) -> String {
    let exe = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target")
        .join(format!("{name}-{}", std::process::id()));
    std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
    let status = Command::new("c++")
        .args(["-std=c++17", &format!("tests/{name}.cpp"), "-o"])
        .arg(&exe)
        .status()
        .unwrap();
    assert!(status.success());
    let output = Command::new(&exe).output().unwrap();
    std::fs::remove_file(&exe).unwrap();
    assert!(output.status.success());
    let reference = String::from_utf8(output.stdout).unwrap();
    reference
}
