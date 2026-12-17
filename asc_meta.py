"""App Store Connect API ile mağaza metinlerini ve ekran görüntülerini günceller (GitHub Actions'ta çalışır, tarayıcı girişi gerekmez).
Ortam: KEY_ID, ISSUER_ID, KEY_PATH (p8 dosyası; değeri hiçbir dosyaya yazılmaz, CI gizlilerinden gelir), BUNDLE_ID.
Klasör düzeni: texts.json, store_tr/1..N.png, store_en/1..N.png
Yalnız "hazırlanıyor" durumundaki sürüme dokunur; incelemeye göndermez."""
import hashlib, json, os, sys, time
import jwt, requests

API = "https://api.appstoreconnect.apple.com/v1/"
LOC = {"tr": "tr", "en": "en-US"}


def token():
    key = open(os.environ["KEY_PATH"]).read()
    return jwt.encode({"iss": os.environ["ISSUER_ID"], "iat": int(time.time()), "exp": int(time.time()) + 1100, "aud": "appstoreconnect-v1"},
                      key, algorithm="ES256", headers={"kid": os.environ["KEY_ID"], "typ": "JWT"})


H = {"Authorization": "Bearer " + token(), "Content-Type": "application/json"}


def call(method, path, body=None, ok=(200, 201, 204)):
    r = requests.request(method, path if path.startswith("http") else API + path, headers=H, data=json.dumps(body) if body else None)
    if r.status_code not in ok: print("HATA", method, path, r.status_code, r.text[:800]); sys.exit(1)
    return r.json() if r.text else {}


texts = json.load(open("texts.json", encoding="utf-8"))
app = call("GET", f"apps?filter[bundleId]={os.environ['BUNDLE_ID']}")["data"][0]
vers = call("GET", f"apps/{app['id']}/appStoreVersions?filter[platform]=IOS&limit=10")["data"]
ver = next(v for v in vers if v["attributes"]["appStoreState"] in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"))
print("sürüm", ver["attributes"]["versionString"], ver["attributes"]["appStoreState"])
locs = {l["attributes"]["locale"]: l for l in call("GET", f"appStoreVersions/{ver['id']}/appStoreVersionLocalizations")["data"]}

for lang, code in LOC.items():
    t = texts[lang]; loc = locs.get(code)
    attrs = {"description": t["description"], "keywords": t["keywords"], "promotionalText": t["promo"]}
    if loc is None:
        loc = call("POST", "appStoreVersionLocalizations", {"data": {"type": "appStoreVersionLocalizations", "attributes": dict(attrs, locale=code),
                    "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": ver["id"]}}}}})["data"]
    else:
        call("PATCH", f"appStoreVersionLocalizations/{loc['id']}", {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"], "attributes": attrs}})
    print(code, "metinler güncellendi")

    files = sorted((f for f in os.listdir("store_" + lang) if f.endswith(".png")), key=lambda f: int(f.split(".")[0]))
    sets = call("GET", f"appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]
    types = [s["attributes"]["screenshotDisplayType"] for s in sets]
    print(code, "mevcut ekran görüntüsü yuvaları:", types)
    want = sets   # önceden 1206x2622 görsellerle doldurulmuş yuvalar
    if not want:
        want = [call("POST", "appScreenshotSets", {"data": {"type": "appScreenshotSets", "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
                     "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"]}}}}})["data"]]
    for s in want:
        for old in call("GET", f"appScreenshotSets/{s['id']}/appScreenshots?limit=50")["data"]:
            call("DELETE", f"appScreenshots/{old['id']}")
        ids = []
        for f in files:
            data = open(os.path.join("store_" + lang, f), "rb").read()
            sc = call("POST", "appScreenshots", {"data": {"type": "appScreenshots", "attributes": {"fileName": f"{lang}_{f}", "fileSize": len(data)},
                      "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": s["id"]}}}}})["data"]
            for op in sc["attributes"]["uploadOperations"]:
                part = data[op["offset"]:op["offset"] + op["length"]]
                r = requests.request(op["method"], op["url"], data=part, headers={h["name"]: h["value"] for h in op["requestHeaders"]})
                if r.status_code >= 300: print("HATA yükleme", f, r.status_code); sys.exit(1)
            call("PATCH", f"appScreenshots/{sc['id']}", {"data": {"type": "appScreenshots", "id": sc["id"], "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
            ids.append(sc["id"])
        call("PATCH", f"appScreenshotSets/{s['id']}/relationships/appScreenshots", {"data": [{"type": "appScreenshots", "id": i} for i in ids]})
        print(code, s["attributes"]["screenshotDisplayType"], len(ids), "ekran görüntüsü yüklendi")

# İşlenme durumunu bekle ve raporla
time.sleep(40)
for l in call("GET", f"appStoreVersions/{ver['id']}/appStoreVersionLocalizations")["data"]:
    for s in call("GET", f"appStoreVersionLocalizations/{l['id']}/appScreenshotSets")["data"]:
        st = [x["attributes"]["assetDeliveryState"]["state"] for x in call("GET", f"appScreenshotSets/{s['id']}/appScreenshots?limit=50")["data"]]
        print(l["attributes"]["locale"], s["attributes"]["screenshotDisplayType"], st)
print("BITTI")
