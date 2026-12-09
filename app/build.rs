// Bettet Icon und Versionsinfo in VMDeploy.exe ein (Icon wird von build\Build.ps1 erzeugt).
fn main() {
    let icon = std::path::Path::new("../build/VMDeploy.ico");
    println!("cargo:rerun-if-changed=../build/VMDeploy.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let mut res = winresource::WindowsResource::new();
    if icon.exists() {
        res.set_icon(icon.to_str().unwrap());
    }
    res.set("ProductName", "VMDeploy");
    res.set("FileDescription", "VMDeploy - Hyper-V Test-VMs");
    if let Err(e) = res.compile() {
        println!("cargo:warning=Ressourcen konnten nicht eingebettet werden: {e}");
    }
}
