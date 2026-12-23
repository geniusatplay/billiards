#!/usr/bin/env python3
"""Writes (or rewrites) the "iOS" export preset in export_presets.cfg.

* version and build number: the same as the game's (project.godot config/version, the Android preset's version/code)
* the camera question iOS shows the first time: "Emerald 8 Ball Pool uses the camera to put the pool table in
  your room (AR)." (the name under the icon) in every language of assets/i18n/strings.csv
* an Xcode project only (application/export_project_only): ios_plugin/ci.sh builds it, unsigned, for Sideloadly
* Sign in with Apple (the com.apple.developer.applesignin entitlement, 24 Nov 2026): it takes effect when the app is
  signed with the team's own profile (Xcode / App Store); an unsigned build re-signed by Sideloadly may lack it,
  and then the game uses Apple's sign-in page in the sign-in sheet instead (needs the Services ID on the server)
* Game Center (com.apple.developer.game-center, 26 Nov 2026): the automatic sign-in; needs the app in App Store Connect
* adverts (8 Dec 2026): GADApplicationIdentifier (AdMob, from src/autoload/ads.gd), Google's SKAdNetworkItems and the
  tracking question's text (NSUserTrackingUsageDescription; other languages: --tracking-strings <exported project dir>)

Run it after a version bump; ios_plugin/ci.sh runs it before every iPhone export too.
Usage: python3 ios_plugin/make_preset.py
"""
import csv
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PRESETS = os.path.join(ROOT, "export_presets.cfg")
CAMERA = "Emerald 8 Ball Pool uses the camera to put the pool table in your room (AR)."
EXCLUDE = ("tests/*, tools/*, docs/*, assets/models/packages/*, assets/models/previews/*, assets/models/source/*, .sync/*, ios_plugin/*, "
           "android_plugin/*, third_party/*, server/*, build/*")


def esc(s):
    return s.replace("\\", "\\\\").replace('"', '\\"')



# 27 Nov 2026: Firebase (Analytics + Crashlytics, linked by ci.sh): collection OFF until the game's Analytics autoload
# turns it on (the player's choice), no IDFV, no ad personalisation, no ad network attribution, no automatic screen events
FIREBASE_PLIST = "".join("<key>%s</key><false/>" % k for k in (
    "FIREBASE_ANALYTICS_COLLECTION_ENABLED", "FirebaseCrashlyticsCollectionEnabled",
    "GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS", "GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED",
    "GOOGLE_ANALYTICS_REGISTRATION_WITH_AD_NETWORK_ENABLED", "FirebaseAutomaticScreenReportingEnabled"))


# 8 Dec 2026: adverts (AdMob). The app id from src/autoload/ads.gd (ADMOB["iOS"]["app"]; Google's test app id while it
# is empty), Google's list of SKAdNetwork ids (developers.google.com/admob/ios/ios14, 8 Dec 2026: Google + the
# third-party buyers it lists), and the text of Apple's tracking question (App Tracking Transparency), English here and
# every other language in <lang>.lproj/InfoPlist.strings (tracking_strings(), run by ci.sh after the export).
TRACKING = "This lets the game show you ads that suit you better. The game works the same whichever you choose."
SKADNETWORK = """cstr6suwn9 4fzdc2evr5 2fnua5tdw4 ydx93a7ass p78axxw29g v72qych5uu ludvb6z3bs cp8zw746q7 3sh42y64q3 c6k4g5qg8m
s39g8k73mm wg4vff78zm 3qy4746246 f38h382jlk hs6bdukanm mlmmfzh3r3 v4nxqhlyqp wzmmz9fp6w su67r6k2v3 yclnxrl5pm
t38b2kh725 7ug5zh24hu gta9lk7p23 vutu7akeur y5ghdn5j9k v9wttpbfk9 n38lu8286q 47vhws6wlr kbd757ywx3 9t245vhmpl
a2p9lx4jpn 22mmun2rn5 44jx6755aq k674qkevps 4468km3ulz 2u9pt9hc89 8s468mfl3y klf5c3l5u5 ppxm28t8ap kbmxgpxpgc
uw77j35x4d 578prtvx9j 4dzt52r2t5 tl55sbb4fm c3frkrj4fj e5fvkxwrpn 8c4e2ghe7u 3rd42ekr43 97r2b46745 3qcr597p9d""".split()


def admob_app_id():
    gd = open(os.path.join(ROOT, "src/autoload/ads.gd"), encoding="utf-8").read()

    def pick(block):
        m = re.search(r'(?s)const %s := \{.*?"iOS": \{"app": "([^"]*)"' % block, gd)
        return m.group(1) if m else ""
    app = pick("ADMOB") or pick("ADMOB_TEST")
    if not re.fullmatch(r"ca-app-pub-\d+~\d+", app):
        raise SystemExit("no AdMob iOS app id in src/autoload/ads.gd")
    return app


def ads_plist():
    sk = "".join("<dict><key>SKAdNetworkIdentifier</key><string>%s.skadnetwork</string></dict>" % i for i in SKADNETWORK)
    return ("<key>GADApplicationIdentifier</key><string>%s</string>"
            "<key>NSUserTrackingUsageDescription</key><string>%s</string>"
            "<key>SKAdNetworkItems</key><array>%s</array>" % (admob_app_id(), TRACKING, sk))


def tracking_strings(xcode_dir):
    """Adds the tracking question's text to every <lang>.lproj/InfoPlist.strings of the exported Xcode project (Godot
    writes those files for the camera question's languages)."""
    rows = list(csv.reader(open(os.path.join(ROOT, "assets/i18n/strings.csv"), encoding="utf-8", newline="")))
    langs = rows[0][1:]
    row = dict(zip(langs, next(r for r in rows if r[0] == TRACKING)[1:]))
    n = 0
    for root, _dirs, files in os.walk(xcode_dir):
        if not root.endswith(".lproj") or "InfoPlist.strings" not in files:
            continue
        lang = os.path.basename(root)[:-len(".lproj")]
        text = row.get(lang) or row.get(lang.replace("-", "_")) or row.get(lang.split("-")[0].split("_")[0])
        if not text:
            continue
        path = os.path.join(root, "InfoPlist.strings")
        raw = open(path, "rb").read()
        enc = "utf-16" if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8"
        body = raw.decode(enc)
        if "NSUserTrackingUsageDescription" in body:
            continue
        body = body.rstrip("\n") + '\n"NSUserTrackingUsageDescription" = "%s";\n' % esc(text)
        open(path, "wb").write(body.encode(enc))
        n += 1
    print("tracking question text added to %d InfoPlist.strings files" % n)


def main():
    project = open(os.path.join(ROOT, "project.godot"), encoding="utf-8").read()
    version = re.search(r'^config/version="([^"]+)"', project, re.M).group(1)
    text = open(PRESETS, encoding="utf-8").read()
    code = re.search(r"^version/code=(\d+)", text, re.M).group(1)

    rows = list(csv.reader(open(os.path.join(ROOT, "assets/i18n/strings.csv"), encoding="utf-8", newline="")))
    langs = rows[0][1:]
    row = next(r for r in rows if r[0] == CAMERA)
    localized = ", ".join('"%s": "%s"' % (lang, esc(t)) for lang, t in zip(langs, row[1:]) if lang != "en")

    # the iOS preset goes after the existing ones, with the next free number
    blocks = re.split(r"(?m)^(?=\[preset\.\d+\]$)", text)
    kept = [b for b in blocks if not re.search(r'(?m)^platform="iOS"$', b)]
    numbers = [int(n) for b in kept for n in re.findall(r"(?m)^\[preset\.(\d+)\]$", b)]
    n = max(numbers) + 1 if numbers else 0

    # v1.1.15: EB_STORE=1 makes the App Store version (export feature "store": no debug menu, no developer options);
    # EB_ADPREVIEW=1 the advert preview (export feature "adpreview": sample adverts at every advert moment; never for
    # the store, and with the debug menu unless EB_STORE is set too)
    feats = [f for f, var in (("store", "EB_STORE"), ("adpreview", "EB_ADPREVIEW")) if os.environ.get(var, "") == "1"]
    features = ",".join(feats)
    ios = f"""[preset.{n}]

name="iOS"
platform="iOS"
runnable=false
advanced_options=false
dedicated_server=false
custom_features="{features}"
export_filter="all_resources"
include_filter=""
exclude_filter="{EXCLUDE}"
export_path="build/ios/EmeraldBreak.ipa"
patches=PackedStringArray()
encryption_include_filters=""
encryption_exclude_filters=""
seed=0
encrypt_pck=false
encrypt_directory=false
script_export_mode=2

[preset.{n}.options]

custom_template/debug=""
custom_template/release=""
architectures/arm64=true
application/app_store_team_id="UNSIGNED00"
application/export_method_debug=1
application/code_sign_identity_debug=""
application/code_sign_identity_release=""
application/provisioning_profile_uuid_debug=""
application/provisioning_profile_uuid_release=""
application/provisioning_profile_specifier_debug=""
application/provisioning_profile_specifier_release=""
application/export_method_release=1
application/bundle_identifier="com.emeraldvortexgames.emeraldbreak"
application/signature=""
application/short_version="{version}"
application/version="{code}"
application/additional_plist_content="{esc(FIREBASE_PLIST + ads_plist())}"
application/icon_interpolation=4
icons/icon_1024x1024="res://assets/app_icon/icon_1024.png"
icons/app_store_1024x1024="res://assets/app_icon/icon_1024.png"
application/export_project_only=true
application/delete_old_export_files_unconditionally=true
application/min_ios_version="15.0"
application/targeted_device_family=2
modules/camera=false
entitlements/increased_memory_limit=false
entitlements/game_center=false
entitlements/push_notifications="Disabled"
entitlements/additional="<key>com.apple.developer.applesignin</key><array><string>Default</string></array><key>com.apple.developer.game-center</key><true/>"
capabilities/access_wifi=false
capabilities/performance_gaming_tier=false
capabilities/performance_a12=false
capabilities/additional=PackedStringArray()
shader_baker/enabled=false
user_data/accessible_from_files_app=false
user_data/accessible_from_itunes_sharing=false
privacy/camera_usage_description="{esc(CAMERA)}"
privacy/camera_usage_description_localized={{{localized}}}
privacy/microphone_usage_description=""
privacy/microphone_usage_description_localized={{}}
privacy/photolibrary_usage_description=""
privacy/photolibrary_usage_description_localized={{}}
privacy/tracking_enabled=false
privacy/tracking_domains=PackedStringArray()
"""
    out = "".join(kept).rstrip("\n") + "\n\n" + ios
    open(PRESETS, "w", encoding="utf-8").write(out)
    print("iOS preset [preset.%d]: version %s (build %s), camera text in %d languages" % (n, version, code, len(langs)))


if __name__ == "__main__":
    import sys
    if len(sys.argv) > 2 and sys.argv[1] == "--tracking-strings":
        tracking_strings(sys.argv[2])
    else:
        main()
