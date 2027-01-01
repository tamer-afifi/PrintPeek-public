import json, pathlib, subprocess
expected = json.loads(pathlib.Path("Config/vendor-blobs.json").read_text())
paths = subprocess.check_output(["git", "ls-files", "-z", "Vendor/ZIPFoundation"]).decode().split("\0")
actual = {p: subprocess.check_output(["git", "hash-object", "--no-filters", p], text=True).strip() for p in paths if p}
assert actual == expected, "Vendor differs from reviewed local source manifest"
print("Verified", len(actual), "vendored files against committed blob manifest")
