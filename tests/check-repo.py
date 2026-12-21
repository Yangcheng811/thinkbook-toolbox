"""Cross-file checks that the compiler can't do. Run: python3 tests/check-repo.py"""
import plistlib
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
errors = []

# The sandboxed widget may read exactly the file the app writes, nothing more.
swift = (root / "app/Sources/ThinkBookKit/WidgetSnapshot.swift").read_text()
m = re.search(r'appendingPathComponent\("(Library/Application Support/[^"]+/widget\.json)"\)', swift)
ent = plistlib.loads((root / "app/Widget/ThinkBookWidget.entitlements").read_bytes())
key = "com.apple.security.temporary-exception.files.home-relative-path.read-only"
if not m:
    errors.append("widget snapshot path not found in WidgetSnapshot.swift")
elif ent.get(key) != ["/" + m[1]]:
    errors.append(f"widget entitlement {ent.get(key)} != ['/{m[1]}']")
if set(ent) != {"com.apple.security.app-sandbox", key} or ent["com.apple.security.app-sandbox"] is not True:
    errors.append(f"unexpected widget entitlements: {sorted(ent)}")

# The method numbers are shared by the kext and the app.
policy = (root / "kext/ThinkBookVPCPolicy.hpp").read_text()
kext = dict((n, int(v)) for n, v in re.findall(r"kTBMethod(\w+)\s*=\s*(\d+)", policy))
vpc = (root / "app/Sources/ThinkBookKit/VPC.swift").read_text()
body = re.search(r"enum VPCMethod[^{]*\{(.*?)\n\s*(?:public|var|static|func|\})", vpc, re.S)
swift_methods = dict((n, int(v)) for n, v in re.findall(r"(\w+)\s*=\s*(\d+)", body[1] if body else ""))
kext.pop("Count", None)
if swift_methods != kext:
    errors.append(f"VPC methods differ: kext {kext}, VPC.swift {swift_methods}")

# Kext version is the same in both Info.plist keys.
info = plistlib.loads((root / "kext/Info.plist").read_bytes())
if info["CFBundleVersion"] != info["CFBundleShortVersionString"]:
    errors.append("kext CFBundleVersion and CFBundleShortVersionString differ")

for e in errors:
    print("FAIL:", e)
if errors:
    sys.exit(1)
print("repo checks passed (widget sandbox, VPC method numbers, kext version)")
