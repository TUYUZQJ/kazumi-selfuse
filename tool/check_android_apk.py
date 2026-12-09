"""检查 Android 源清单及实际 APK 的应用标识、ABI 和图标。"""

import argparse
from pathlib import Path
import re
import subprocess
from xml.etree import ElementTree
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "android/app"
APPLICATION_ID = "com.predidit.kazumi.selfuse"
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def check_sources():
    gradle = (APP / "build.gradle").read_text(encoding="utf-8")
    ndk_filter = r"defaultConfig\s*\{[^{}]*\bndk\s*\{\s*abiFilters 'arm64-v8a'\s*\}"
    require(
        re.search(ndk_filter, gradle),
        "defaultConfig 未声明仅 arm64-v8a 的 ABI 过滤",
    )
    main_manifest = ElementTree.parse(APP / "src/main/AndroidManifest.xml")
    application = main_manifest.find("application")
    require(
        application is not None and application.get(ANDROID_NS + "label") == "@string/app_name",
        "主清单的应用名未引用字符串资源",
    )
    for manifest in (APP / "src").rglob("AndroidManifest.xml"):
        contents = manifest.read_text(encoding="utf-8")
        require("com.predidit.kazumi" not in contents, f"清单包含硬编码包名：{manifest}")
        root = ElementTree.fromstring(contents)
        for provider in root.iter("provider"):
            authorities = provider.get(ANDROID_NS + "authorities", "").split(";")
            require(
                all(value.startswith("${applicationId}.") for value in authorities),
                f"Provider authority 未使用 applicationId 占位符：{manifest}",
            )


def check_apk(aapt2, apk):
    def dump(*arguments):
        return subprocess.check_output([aapt2, "dump", *arguments, apk], encoding="utf-8")

    badging = dump("badging")
    package = re.search(r"^package: name='([^']+)'", badging, re.M)
    require(package and package[1] == APPLICATION_ID, "APK 包名不符合预期")
    require("application-label:'Kazumi 自用版'" in badging, "APK 应用名不符合预期")

    xmltree = dump("xmltree", "--file", "AndroidManifest.xml")
    authorities = re.findall(r':authorities\([^)]*\)="([^"]+)"', xmltree)
    require(
        f"{APPLICATION_ID}.update.fileprovider" in authorities,
        "合并后的清单缺少更新 FileProvider authority",
    )
    require(
        all(value.startswith(APPLICATION_ID + ".")
            for group in authorities for value in group.split(";")),
        "合并后的清单存在未按应用包名隔离的 authority",
    )

    with ZipFile(apk) as archive:
        files = archive.namelist()
        abis = {
            name.split("/")[1]
            for name in files
            if name.startswith("lib/") and name.endswith(".so")
        }
        require(abis == {"arm64-v8a"}, f"APK 实际 ABI 不符合预期：{abis}")
        for library in ("libapp.so", "libmpv.so", "libflutter.so"):
            require(f"lib/arm64-v8a/{library}" in files, f"APK 缺少 {library}")
        require(
            not any(name.startswith("assets/flutter_assets/assets/images/logo/") for name in files),
            "APK 包含桌面/iOS 图标或重复的 Android 启动图标源文件",
        )
        require(
            "assets/flutter_assets/assets/fonts/MiSans-Regular.ttf" in files,
            "APK 缺少 Flutter 和 libass 共用的 MiSans 字体",
        )

    for line in badging.splitlines():
        if line.startswith(("package:", "application-label:", "native-code:")):
            print(line)
    for authority in authorities:
        print(f"authority: {authority}")
    print("APK 原生库和 Flutter 资源检查通过")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path, help="已构建的 profile APK")
    parser.add_argument("--aapt2", required=True, type=Path, help="Android SDK 的 aapt2 可执行文件")
    args = parser.parse_args()
    check_sources()
    check_apk(args.aapt2, args.apk)


if __name__ == "__main__":
    main()
