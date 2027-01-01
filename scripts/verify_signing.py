import json, os, pathlib, plistlib, re, subprocess, sys

TARGETS = {
    "PrintPeek": "com.tamerafifi.printpeek",
    "PrintPeekPreview": "com.tamerafifi.printpeek.preview",
    "PrintPeekThumbnail": "com.tamerafifi.printpeek.thumbnail",
}
EXPECTED = {"com.apple.security.app-sandbox": True}

def settings():
    for configuration in ("Debug", "Release"):
        for target, identifier in TARGETS.items():
            raw = subprocess.check_output(["xcodebuild", "-project", "PrintPeek.xcodeproj", "-target", target,
                                           "-configuration", configuration, "-showBuildSettings", "-json"])
            matches = [x["buildSettings"] for x in json.loads(raw) if x["target"] == target]
            assert len(matches) == 1, (target, configuration)
            s = matches[0]
            for key, expected in {"ENABLE_APP_SANDBOX":"YES", "ENABLE_HARDENED_RUNTIME":"YES",
                                  "ENABLE_DEBUG_DYLIB":"NO", "CODE_SIGN_INJECT_BASE_ENTITLEMENTS":"NO", "PRODUCT_BUNDLE_IDENTIFIER":identifier}.items():
                assert s.get(key) == expected, (target, configuration, key, s.get(key))
            if configuration == "Debug":
                assert "--options=runtime" in s.get("OTHER_CODE_SIGN_FLAGS", "").split(), (target, configuration)
            if target != "PrintPeek":
                assert s.get("APPLICATION_EXTENSION_API_ONLY") == "YES", target
            path = pathlib.Path(s["CODE_SIGN_ENTITLEMENTS"])
            if not path.is_absolute():
                path = pathlib.Path(s["SRCROOT"]) / path
            assert plistlib.loads(path.read_bytes()) == EXPECTED, (target, configuration, path)
            print("Verified generated settings:", target, configuration)

def artifacts():
    configuration = sys.argv[2] if len(sys.argv) > 2 else "Release"
    assert configuration in ("Debug", "Release")
    build = "printpeek-debug-build" if configuration == "Debug" else "printpeek-build"
    host = pathlib.Path(os.environ["RUNNER_TEMP"]) / build / "Build/Products" / configuration / "PrintPeek.app"
    extensions = sorted((host / "Contents/PlugIns").glob("*.appex"))
    assert len(extensions) == 2, extensions
    identifiers = set()
    for bundle in [*extensions, host]:
        plist = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        identifiers.add(plist["CFBundleIdentifier"])
        subprocess.run(["codesign", "--verify", "--strict", str(bundle)], check=True)
        signed = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", str(bundle)])
        assert plistlib.loads(signed) == EXPECTED, str(bundle)
        details = subprocess.run(["codesign", "-d", "--verbose=4", str(bundle)], check=True, capture_output=True, text=True)
        flags = re.search(r"CodeDirectory[^\n]*flags=0x([0-9a-fA-F]+)", details.stderr)
        assert flags and int(flags.group(1), 16) & 0x10000, details.stderr
        print("Verified project-signed exact entitlements and runtime flag:", plist["CFBundleIdentifier"])
    assert identifiers == set(TARGETS.values()), identifiers
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(host)], check=True)
    print("Ad-hoc signing only; distribution identity, platform enforcement and notarization require real signing.")

if __name__ == "__main__":
    {"settings": settings, "artifacts": artifacts}[sys.argv[1]]()
