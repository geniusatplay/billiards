#!/usr/bin/env python3
"""App Store Connect through Apple's API (8 Dec 2026): read and set what the App Store page needs before review.

    python3 ios_plugin/asc_store.py show                 # app, version, age rating, availability, price, builds
    python3 ios_plugin/asc_store.py get <path> [k=v ...] # any GET, e.g. apps/6839666893/appInfos
    python3 ios_plugin/asc_store.py patch <type> <id> <json attributes>
    python3 ios_plugin/asc_store.py post <path> <json body>

Uses the App Store Connect API key "Emerald 8 Ball Pool CI" (key id 2CAD29DLAB) from keys/AuthKey_2CAD29DLAB.p8 (or
~/.appstoreconnect/private_keys/). Nothing secret is printed. Needs PyJWT and cryptography.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KEY_ID = os.environ.get("ASC_KEY_ID", "2CAD29DLAB")
ISSUER = os.environ.get("ASC_ISSUER_ID", "530c1faa-a59e-4a14-a33a-8adaa953e2db")
APP_ID = "6839666893"
API = "https://api.appstoreconnect.apple.com/"


def key_bytes() -> bytes:
    for p in (os.path.join(ROOT, "keys", "AuthKey_%s.p8" % KEY_ID),
              os.path.expanduser("~/.appstoreconnect/private_keys/AuthKey_%s.p8" % KEY_ID)):
        if os.path.exists(p):
            return open(p, "rb").read()
    raise SystemExit("App Store Connect API key not found")


def token() -> str:
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      key_bytes(), algorithm="ES256", headers={"kid": KEY_ID, "typ": "JWT"})


def call(method: str, path: str, body=None, params=None):
    if not path.startswith("v1/") and not path.startswith("v2/") and not path.startswith("v3/"):
        path = "v1/" + path
    url = API + path + ("?" + urllib.parse.urlencode(params) if params else "")
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {"raw": raw.decode(errors="replace")[:2000]}


def brief(obj, keys=None):
    out = []
    for d in (obj.get("data") if isinstance(obj.get("data"), list) else [obj.get("data")]):
        if not d:
            continue
        a = d.get("attributes", {})
        if keys:
            a = {k: a.get(k) for k in keys}
        out.append({"type": d.get("type"), "id": d.get("id"), **a})
    return out


def show():
    st, app = call("GET", "apps/" + APP_ID)
    print("app", st, brief(app, ["name", "bundleId", "sku", "primaryLocale"]))
    st, vers = call("GET", "apps/%s/appStoreVersions" % APP_ID, params={"limit": 5})
    print("versions", st, brief(vers, ["versionString", "appStoreState", "releaseType", "platform"]))
    st, infos = call("GET", "apps/%s/appInfos" % APP_ID)
    print("appInfos", st, brief(infos, ["appStoreState", "state", "appStoreAgeRating", "brazilAgeRating"]))
    for d in infos.get("data", []):
        st, ar = call("GET", "appInfos/%s/ageRatingDeclaration" % d["id"])
        print("ageRatingDeclaration", st, json.dumps(ar.get("data", ar), indent=1)[:3000])
    st, av = call("GET", "v1/apps/%s/appAvailabilityV2" % APP_ID)
    print("availability", st, json.dumps(av, indent=1)[:1500])
    st, builds = call("GET", "builds", params={"filter[app]": APP_ID, "limit": 5, "sort": "-uploadedDate"})
    print("builds", st, brief(builds, ["version", "processingState", "uploadedDate"]))


def main():
    a = sys.argv[1:]
    if not a or a[0] == "show":
        show()
    elif a[0] == "get":
        params = dict(x.split("=", 1) for x in a[2:])
        st, r = call("GET", a[1], params=params)
        print(st, json.dumps(r, indent=1)[:20000])
    elif a[0] == "patch":
        st, r = call("PATCH", "%s/%s" % (a[1], a[2]), {"data": {"type": a[1], "id": a[2], "attributes": json.loads(a[3])}})
        print(st, json.dumps(r, indent=1)[:6000])
    elif a[0] == "post":
        st, r = call("POST", a[1], json.loads(a[2]))
        print(st, json.dumps(r, indent=1)[:6000])
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
