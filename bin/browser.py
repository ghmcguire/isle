"""isle browser [--remove]: let the Isle Media extension talk to the app, then load extension/ in your browser."""
import json, os, sys

EXT_ID = "clgbmjeieaihflkgbffmembcaobeppaa"
ROOTS = ["Yab/Chromium", "Google/Chrome", "Chromium", "Microsoft Edge", "BraveSoftware/Brave-Browser", "Arc/User Data"]
manifest = {
    "name": "dev.gabemcg.isle",
    "description": "Isle notch app",
    "path": "/Applications/Isle.app/Contents/MacOS/Isle",
    "type": "stdio",
    "allowed_origins": [f"chrome-extension://{EXT_ID}/"],
}
support = os.path.expanduser("~/Library/Application Support")
for root in ROOTS:
    if not os.path.isdir(os.path.join(support, root)):
        continue
    path = os.path.join(support, root, "NativeMessagingHosts", "dev.gabemcg.isle.json")
    if "--remove" in sys.argv:
        if os.path.exists(path):
            os.remove(path)
            print("Removed", path)
        continue
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(manifest, f, indent=2)
    print("Wrote", path)
if "--remove" not in sys.argv:
    folder = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "extension")
    print(f"\nNow open your browser's extensions page, turn on Developer mode, choose Load unpacked, and pick:\n  {folder}")
