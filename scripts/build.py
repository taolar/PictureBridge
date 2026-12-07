#!/usr/bin/env python3
"""Build a signed universal app and a transportable zip, without changing user data."""
import os
import pathlib
import plistlib
import subprocess
import shutil

ROOT = pathlib.Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
APP = DIST / "图桥.app"

def run(args):
    subprocess.run(args, cwd=ROOT, check=True)

def main():
    run(["swift", "build", "-c", "release", "--arch", "arm64", "--arch", "x86_64"])
    binary_dir = pathlib.Path(subprocess.check_output(["swift", "build", "-c", "release", "--arch", "arm64", "--arch", "x86_64", "--show-bin-path"], cwd=ROOT, text=True).strip())
    if APP.exists():
        shutil.rmtree(APP)
    macos = APP / "Contents/MacOS"
    resources = APP / "Contents/Resources"
    macos.mkdir(parents=True)
    resources.mkdir()
    shutil.copy2(binary_dir / "PictureBridge", macos / "PictureBridge")
    info = {
        "CFBundleIdentifier": os.environ.get("PICTUREBRIDGE_BUNDLE_ID", "io.github.taolar.PictureBridge"),
        "CFBundleName": "图桥",
        "CFBundleDisplayName": "图桥",
        "CFBundleExecutable": "PictureBridge",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "1.0.8",
        "CFBundleVersion": "9",
        "CFBundleIconFile": "AppIcon",
        "LSMinimumSystemVersion": "13.0",
        "LSUIElement": True,
        "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
        "NSPhotoLibraryUsageDescription": "将你选择的文件夹中的图片导入本机专属相簿，并核对导入结果。图片通过系统 iCloud 照片同步到你的设备。",
        "NSPhotoLibraryAddUsageDescription": "将你选择的图片加入苹果照片图库，保留本地原图。",
    }
    with (APP / "Contents/Info.plist").open("wb") as f:
        plistlib.dump(info, f)
    run(["swift", str(ROOT / "scripts/generate-icon.swift"), str(DIST / "AppIcon.iconset")])
    run(["iconutil", "-c", "icns", str(DIST / "AppIcon.iconset"), "-o", str(resources / "AppIcon.icns")])
    bundle_id = os.environ.get("PICTUREBRIDGE_BUNDLE_ID", "io.github.taolar.PictureBridge")
    run(["codesign", "--force", "--sign", "-", "--identifier", bundle_id, "--requirements", f'=designated => identifier "{bundle_id}"', str(APP)])
    run(["codesign", "--verify", "--deep", "--strict", str(APP)])
    archive = DIST / "图桥-1.0.8-Mac.zip"
    if archive.exists():
        archive.unlink()
    run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(APP), str(archive)])
    print(f"APP: {APP}\nZIP: {archive}")

if __name__ == "__main__":
    main()
