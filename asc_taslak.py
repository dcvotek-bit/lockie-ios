"""App Store Connect taslakları (GitHub Actions'ta çalışır): yeni sürüm metinleri, ürün sayfası testleri, uygulama içi etkinlik, özel ürün sayfaları.
Plan: plan.json. Var olanı yeniden açmaz (ada göre bulur), GONDER boşsa hiçbir şeyi incelemeye göndermez; test başlatmaz.
Ortam: KEY_ID, ISSUER_ID, KEY_PATH (değerler CI gizlilerinden)."""
import hashlib, json, os, sys, time
import jwt, requests
B = "https://api.appstoreconnect.apple.com/"
def token(): return jwt.encode({"iss": os.environ["ISSUER_ID"], "iat": int(time.time()), "exp": int(time.time()) + 1100, "aud": "appstoreconnect-v1"}, open(os.environ["KEY_PATH"]).read(), algorithm="ES256", headers={"kid": os.environ["KEY_ID"], "typ": "JWT"})
H = {"Authorization": "Bearer " + token(), "Content-Type": "application/json"}; FAIL = []
class Err(Exception): pass
def call(m, p, body=None):
    for deneme in range(4):   # Apple bazen yanıt vermez
        try: r = requests.request(m, B + (p if p[:2] in ("v1", "v2") else "v1/" + p), headers=H, data=json.dumps(body) if body else None, timeout=60)
        except requests.exceptions.RequestException:
            if deneme == 3 or m == "POST": raise   # yanıtsız kalan POST yinelenirse çift kayıt açabilir
            time.sleep(8); continue
        if r.status_code == 429 or (r.status_code >= 500 and m != "POST"): time.sleep(8 * (deneme + 1)); continue
        break
    if r.status_code >= 300: raise Err(f"{m} {p} {r.status_code} {r.text[:3000]}")
    return r.json() if r.text else {}
def get(p): return call("GET", p)["data"]
def post(typ, attrs, rel, path=None, inc=None):
    d = {"data": {"type": typ, "attributes": attrs, "relationships": {k: {"data": v if isinstance(v, list) else {"type": v[0], "id": v[1]}} for k, v in rel.items()}}}
    if inc: d["included"] = inc
    return call("POST", path or typ, d)["data"]
def patch(typ, i, attrs): return call("PATCH", f"{typ}/{i}", {"data": {"type": typ, "id": i, "attributes": attrs}})
def upload(typ, f, attrs, rel):
    data = open(f, "rb").read(); s = post(typ, dict(attrs, fileName=os.path.basename(f), fileSize=len(data)), rel)
    for op in s["attributes"]["uploadOperations"]:
        r = requests.request(op["method"], op["url"], data=data[op["offset"]:op["offset"] + op["length"]], headers={h["name"]: h["value"] for h in op["requestHeaders"]}, timeout=60)
        if r.status_code >= 300: raise Err(f"yükleme {f} {r.status_code}")
    a = {"uploaded": True}
    if typ == "appScreenshots": a["sourceFileChecksum"] = hashlib.md5(data).hexdigest()
    patch(typ, s["id"], a); return s["id"]
YUVA = {(1206, 2622): "APP_IPHONE_61", (1179, 2556): "APP_IPHONE_61", (1290, 2796): "APP_IPHONE_67"}   # ölçüsü uymayan görseli Apple sonradan reddeder
def durum(x): return ((x["attributes"].get("assetDeliveryState") or {}).get("state"))
def bekle(yol):   # Apple görselleri işlemeyi bitirene kadar bekle; kabul edilen sayısı
    for _ in range(30):
        x = get(yol)
        if all(durum(i) in ("COMPLETE", "FAILED") for i in x): break
        time.sleep(4)
    return sum(durum(i) == "COMPLETE" for i in x)
def shots(rel, loc, folder):   # klasördeki 1..N.png → ölçüsüne uyan yuva
    files = sorted((f for f in os.listdir(folder) if f.endswith(".png")), key=lambda f: int(f.split(".")[0]))
    if not 1 <= len(files) <= 10: raise Err(f"{folder}: {len(files)} görsel (en çok 10); hiçbir şey silinmedi")
    with open(os.path.join(folder, "1.png"), "rb") as f: b = f.read(24)
    yuva = YUVA[(int.from_bytes(b[16:20], "big"), int.from_bytes(b[20:24], "big"))]; typ = rel + "s"; sets = []
    for s in get(f"{typ}/{loc}/appScreenshotSets"):
        if s["attributes"]["screenshotDisplayType"] == yuva: sets.append(s); continue
        x = get(f"appScreenshotSets/{s['id']}/appScreenshots")
        if x and all(durum(i) == "FAILED" for i in x): call("DELETE", f"appScreenshotSets/{s['id']}"); print("   yanlış yuvadaki reddedilmiş görseller silindi")
    s = sets[0] if sets else post("appScreenshotSets", {"screenshotDisplayType": yuva}, {rel: (typ, loc)})
    if get(f"appScreenshotSets/{s['id']}/appScreenshots"):
        old = get(f"appScreenshotSets/{s['id']}/appScreenshots")
        if not YENILE and [i["attributes"]["fileName"] for i in old] == files and all(durum(i) == "COMPLETE" for i in old): print("   görseller zaten var"); return
        call("DELETE", f"appScreenshotSets/{s['id']}")   # yalnız taslak yuvası; görselleri tek tek silmek Apple'da gecikiyor ve sırayı bozuyor
        for _ in range(30):
            if all(x["id"] != s["id"] for x in get(f"{typ}/{loc}/appScreenshotSets")): break
            time.sleep(4)
        time.sleep(10); s = post("appScreenshotSets", {"screenshotDisplayType": yuva}, {rel: (typ, loc)})
    ids = [upload("appScreenshots", os.path.join(folder, f), {}, {"appScreenshotSet": ("appScreenshotSets", s["id"])}) for f in files]
    call("PATCH", f"appScreenshotSets/{s['id']}/relationships/appScreenshots", {"data": [{"type": "appScreenshots", "id": i} for i in ids]})
    ok = bekle(f"appScreenshotSets/{s['id']}/appScreenshots"); print("  ", folder, yuva, f"{ok}/{len(ids)} kabul edildi", flush=True)
    if ok != len(ids): FAIL.append(folder)
YENILE = os.environ.get("YENILE") == "1"   # taslak görselleri yenileriyle değiştir
EDIT = ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED")
def version(app, p):
    vs = get(f"apps/{app}/appStoreVersions?filter[platform]=IOS&limit=10"); v = next((v for v in vs if v["attributes"]["appStoreState"] in EDIT), None)
    if v is not None and v["attributes"]["versionString"] != p["version"]: print("  sürüm", v["attributes"]["versionString"], "→", p["version"]); v = patch("appStoreVersions", v["id"], {"versionString": p["version"]})["data"]
    if v is None: v = post("appStoreVersions", {"platform": "IOS", "versionString": p["version"], "releaseType": "MANUAL"}, {"app": ("apps", app)})
    print(" sürüm", v["attributes"]["versionString"], v["attributes"]["appStoreState"])
    for l in get(f"appStoreVersions/{v['id']}/appStoreVersionLocalizations"):
        t = p["text"].get(l["attributes"]["locale"])
        a = l["attributes"]; print("  ", a["locale"], "tanıtım adresi:", a["marketingUrl"], "· açıklama", len(a["description"] or ""), "→", len((t or {}).get("description") or a["description"] or ""))
        if a["marketingUrl"] != SITE: t = dict(t or {}, marketingUrl=SITE)
        if t: patch("appStoreVersionLocalizations", l["id"], t); print("  ", l["attributes"]["locale"], "metin; önceki kelimeler:", l["attributes"]["keywords"])
    for l in get(f"appStoreVersions/{v['id']}/appStoreVersionLocalizations"):
        if l["attributes"]["locale"] in p.get("shots", {}): shots("appStoreVersionLocalization", l["id"], p["shots"][l["attributes"]["locale"]])
    info = next(i for i in get(f"apps/{app}/appInfos") if i["attributes"].get("state", i["attributes"].get("appStoreState")) in EDIT)
    for l in get(f"appInfos/{info['id']}/appInfoLocalizations"):
        s = p.get("subtitle", {}).get(l["attributes"]["locale"]); print("  ", l["attributes"]["locale"], "alt başlık:", l["attributes"]["subtitle"], "→", s or "aynı")
        a = {k: v for k, v in (("subtitle", s), ("privacyPolicyUrl", p.get("privacy"))) if v}
        if a: patch("appInfoLocalizations", l["id"], a)
def test(app, p):
    e = next((e for e in get(f"apps/{app}/appStoreVersionExperimentsV2") if e["attributes"]["name"] == p["name"]), None) or post("appStoreVersionExperiments", {"name": p["name"], "platform": "IOS", "trafficProportion": p["traffic"]}, {"app": ("apps", app)}, "v2/appStoreVersionExperiments")
    ts = call("GET", f"v2/appStoreVersionExperiments/{e['id']}/appStoreVersionExperimentTreatments")["data"]
    t = ts[0] if ts else post("appStoreVersionExperimentTreatments", {"name": p["treatment"]}, {"appStoreVersionExperimentV2": ("appStoreVersionExperiments", e["id"])})
    ls = {l["attributes"]["locale"]: l for l in get(f"appStoreVersionExperimentTreatments/{t['id']}/appStoreVersionExperimentTreatmentLocalizations")}
    print(" test", p["name"], e["attributes"]["state"])
    for loc, folder in p["shots"].items():
        l = ls.get(loc) or post("appStoreVersionExperimentTreatmentLocalizations", {"locale": loc}, {"appStoreVersionExperimentTreatment": ("appStoreVersionExperimentTreatments", t["id"])})
        shots("appStoreVersionExperimentTreatmentLocalization", l["id"], folder)
def event(app, p):
    e = next((e for e in get(f"apps/{app}/appEvents") if e["attributes"]["referenceName"] == p["name"]), None)
    if e is None:
        terr = [t["id"] for t in get("territories?limit=200")]
        e = post("appEvents", {"referenceName": p["name"], "badge": p["badge"], "primaryLocale": p["primary"], "priority": "NORMAL", "purpose": "APPROPRIATE_FOR_ALL_USERS", "purchaseRequirement": "NO_COST_ASSOCIATED",
                               "territorySchedules": [dict(p["dates"], territories=terr)]}, {"app": ("apps", app)})
    elif e["attributes"]["eventState"] == "DRAFT": patch("appEvents", e["id"], {"territorySchedules": [dict(p["dates"], territories=[t["id"] for t in get("territories?limit=200")])]})
    print(" etkinlik", p["name"], e["attributes"]["eventState"]); ls = {l["attributes"]["locale"]: l for l in get(f"appEvents/{e['id']}/localizations")}
    for loc, t in p["text"].items():
        if loc in ls: patch("appEventLocalizations", ls[loc]["id"], t); l = ls[loc]
        else: l = post("appEventLocalizations", dict(t, locale=loc), {"appEvent": ("appEvents", e["id"])})
        old = get(f"appEventLocalizations/{l['id']}/appEventScreenshots")
        yenile = YENILE or len(old) != len(p["images"]) or any(durum(i) != "COMPLETE" for i in old)
        if yenile:
            for x in old: call("DELETE", f"appEventScreenshots/{x['id']}")
        if yenile:
            for typ, f in p["images"].items(): upload("appEventScreenshots", f, {"appEventAssetType": typ}, {"appEventLocalization": ("appEventLocalizations", l["id"])})
        ok = bekle(f"appEventLocalizations/{l['id']}/appEventScreenshots"); print("  ", loc, f"etkinlik görseli {ok}/{len(p['images'])} kabul edildi", flush=True)
        if ok != len(p["images"]): FAIL.append("etkinlik " + loc)
def page(app, p):
    c = next((c for c in get(f"apps/{app}/appCustomProductPages") if c["attributes"]["name"] == p["name"]), None)
    locs = list(p["text"]); inc = [{"type": "appCustomProductPageVersions", "id": "${v}", "relationships": {"appCustomProductPageLocalizations": {"data": [{"type": "appCustomProductPageLocalizations", "id": "${" + l + "}"} for l in locs]}}}]
    inc += [{"type": "appCustomProductPageLocalizations", "id": "${" + l + "}", "attributes": {"locale": l, "promotionalText": p["text"][l]}} for l in locs]
    c = c or post("appCustomProductPages", {"name": p["name"]}, {"app": ("apps", app), "appCustomProductPageVersions": [{"type": "appCustomProductPageVersions", "id": "${v}"}]}, inc=inc); print(" sayfa", p["name"])
    v = get(f"appCustomProductPages/{c['id']}/appCustomProductPageVersions")[0]
    for l in get(f"appCustomProductPageVersions/{v['id']}/appCustomProductPageLocalizations"): shots("appCustomProductPageLocalization", l["id"], p["shots"][l["attributes"]["locale"]])
SITE = "https://zorbiqgames.com"   # app-ads.txt burada da var; AdMob bu adreste arar
def links(app, ad):   # destek ve gizlilik sayfaları, bütün dillerde; yayındaki sürüm kilitliyse Apple reddeder
    for v in get(f"apps/{app}/appStoreVersions?filter[platform]=IOS&limit=2"):
        for l in get(f"appStoreVersions/{v['id']}/appStoreVersionLocalizations"):
          for alan, u in (("supportUrl", f"https://zorbiqgames.com/destek/{ad}"), ("marketingUrl", SITE)):
            if l["attributes"][alan] == u: continue
            try: patch("appStoreVersionLocalizations", l["id"], {alan: u}); s = "tamam"
            except Err as x:
                s = "KİLİTLİ" if "409" in str(x) else str(x)[:300]
                if s != "KİLİTLİ": FAIL.append("links")
            print("  ", alan, v["attributes"]["versionString"], v["attributes"]["appStoreState"], l["attributes"]["locale"], s)
    for i in get(f"apps/{app}/appInfos"):
        for l in get(f"appInfos/{i['id']}/appInfoLocalizations"):
            u = f"https://zorbiqgames.com/gizlilik/{ad}"
            if l["attributes"]["privacyPolicyUrl"] == u: continue
            try: patch("appInfoLocalizations", l["id"], {"privacyPolicyUrl": u}); s = "tamam"
            except Err as x:
                s = "KİLİTLİ" if "409" in str(x) else str(x)[:300]
                if s != "KİLİTLİ": FAIL.append("links")
            print("  gizlilik", i["attributes"].get("state"), l["attributes"]["locale"], s)
def gonder(app, p):   # GONDER=1: son derlemeyi bağla, eksik yoksa sürümü incelemeye gönder. Yalnız sürüm gider; etkinlik, test ve özel sayfa gitmez
    v = next(v for v in get(f"apps/{app}/appStoreVersions?filter[platform]=IOS&limit=10") if v["attributes"]["appStoreState"] in EDIT)
    if v["attributes"]["versionString"] != p["version"]: raise Err("sürüm numarası plandan farklı")
    for tur in range(80):   # Apple yüklenen derlemeyi işleyene dek bekle (en çok 40 dk)
        if tur % 20 == 19: H["Authorization"] = "Bearer " + token()
        bs = [b for b in get(f"builds?filter[app]={app}&filter[preReleaseVersion.version]={p['version']}&sort=-uploadedDate&limit=5") if int(b["attributes"]["version"]) >= p["build"]]
        son = bs[0]["attributes"]["processingState"] if bs else "görünmüyor"
        if tur == 0 or son not in ("PROCESSING", "görünmüyor"): print(" derleme durumu:", son, flush=True)
        if son not in ("PROCESSING", "görünmüyor"): break
        time.sleep(30)
    if son != "VALID": raise Err(f"derleme {p['build']} hazır değil: {son}")
    b = bs[0]; print(" derleme", b["attributes"]["version"], b["attributes"]["uploadedDate"], "şifreleme beyanı:", b["attributes"]["usesNonExemptEncryption"])
    call("PATCH", f"appStoreVersions/{v['id']}/relationships/build", {"data": {"type": "builds", "id": b["id"]}})
    for l in get(f"appStoreVersions/{v['id']}/appStoreVersionLocalizations"):
        a = l["attributes"]; eksik = [k for k in ("description", "keywords", "supportUrl", "marketingUrl", "whatsNew") if not a[k]]
        if eksik: raise Err(f"{a['locale']} eksik: {eksik}")
    for l in get(f"appStoreVersions/{v['id']}/appStoreVersionLocalizations"): yuvalar(l)
    rs = get(f"reviewSubmissions?filter[app]={app}&filter[platform]=IOS&filter[state]=READY_FOR_REVIEW,WAITING_FOR_REVIEW,IN_REVIEW,UNRESOLVED_ISSUES")
    for r in rs: print("  açık gönderim", r["id"], r["attributes"]["state"])
    r = next((r for r in rs if r["attributes"]["state"] == "READY_FOR_REVIEW"), None) or post("reviewSubmissions", {"platform": "IOS"}, {"app": ("apps", app)})
    items = call("GET", f"reviewSubmissions/{r['id']}/items?include=appStoreVersion")["data"]
    if len(items) > 1 or (items and not (items[0]["relationships"].get("appStoreVersion") or {}).get("data")): raise Err("gönderim taslağında başka öğe var; gönderilmedi")
    if not items: post("reviewSubmissionItems", {}, {"reviewSubmission": ("reviewSubmissions", r["id"]), "appStoreVersion": ("appStoreVersions", v["id"])})
    patch("reviewSubmissions", r["id"], {"submitted": True}); time.sleep(5)
    print(" İNCELEMEYE GÖNDERİLDİ:", p["version"], call("GET", f"reviewSubmissions/{r['id']}")["data"]["attributes"]["state"], call("GET", f"appStoreVersions/{v['id']}")["data"]["attributes"]["appStoreState"])
def yuvalar(l): print("   ", l["attributes"]["locale"], [(x["attributes"]["screenshotDisplayType"], [i["attributes"]["fileName"] for i in get(f"appScreenshotSets/{x['id']}/appScreenshots")]) for x in get(f"appStoreVersionLocalizations/{l['id']}/appScreenshotSets")])
def durumlar(app, p):   # GONDER doluyken öbür oyunlar yalnız okunur
    for v in get(f"apps/{app}/appStoreVersions?filter[platform]=IOS&limit=2"): print("  ", v["attributes"]["versionString"], v["attributes"]["appStoreState"], v["attributes"]["releaseType"])
    for b in get(f"builds?filter[app]={app}&sort=-uploadedDate&limit=2"): print("   derleme", b["attributes"]["version"], b["attributes"]["processingState"])
    v = next((v for v in get(f"apps/{app}/appStoreVersions?filter[platform]=IOS&limit=5") if v["attributes"]["appStoreState"] in EDIT), None)
    for l in get(f"appStoreVersions/{v['id']}/appStoreVersionLocalizations") if v else []: yuvalar(l)
def etkinlik_gonder(app, p):   # GONDER="etkinlik:<oyun>": yalnız uygulama içi etkinliği, ayrı bir gönderimle incelemeye yollar
    e = next(e for e in get(f"apps/{app}/appEvents") if e["attributes"]["referenceName"] == p["name"]); a = e["attributes"]
    print(" etkinlik", a["referenceName"], a["eventState"], a["badge"], a["territorySchedules"][0]["publishStart"], "→", a["territorySchedules"][0]["eventEnd"])
    if a["eventState"] not in ("DRAFT", "READY_FOR_REVIEW"): print("  zaten gönderilmiş"); return
    if a.get("deepLink") != p["deepLink"]: patch("appEvents", e["id"], {"deepLink": p["deepLink"]}); print("  bağlantı", p["deepLink"])   # Apple zorunlu tutuyor
    rs = get(f"reviewSubmissions?filter[app]={app}&filter[platform]=IOS&filter[state]=READY_FOR_REVIEW,WAITING_FOR_REVIEW,IN_REVIEW,UNRESOLVED_ISSUES")
    for r in rs: print("  açık gönderim", r["id"], r["attributes"]["state"])
    r = next((r for r in rs if r["attributes"]["state"] == "READY_FOR_REVIEW"), None) or post("reviewSubmissions", {"platform": "IOS"}, {"app": ("apps", app)})
    items = call("GET", f"reviewSubmissions/{r['id']}/items?include=appEvent")["data"]
    if len(items) > 1 or (items and not (items[0]["relationships"].get("appEvent") or {}).get("data")): raise Err("gönderim taslağında başka öğe var; gönderilmedi")
    if not items: post("reviewSubmissionItems", {}, {"reviewSubmission": ("reviewSubmissions", r["id"]), "appEvent": ("appEvents", e["id"])})
    patch("reviewSubmissions", r["id"], {"submitted": True}); time.sleep(5)
    print(" ETKİNLİK İNCELEMEYE GÖNDERİLDİ:", call("GET", f"reviewSubmissions/{r['id']}")["data"]["attributes"]["state"], call("GET", f"appEvents/{e['id']}")["data"]["attributes"]["eventState"])
GONDER = [x for x in os.environ.get("GONDER", "").split(",") if x]   # incelemeye gidecek oyun adları; boşsa hiçbir şey gönderilmez
for g in json.load(open("plan.json", encoding="utf-8")):
    print("==", g["name"], flush=True); H["Authorization"] = "Bearer " + token()   # anahtar 18 dakika geçerli
    for kind, f in (("version", version), ("test", test), ("event", event), ("pages", page), ("links", links)) if not GONDER else ((("links", links),) if "adres" in GONDER else ()) + (("version", gonder if g["name"] in GONDER else durumlar),) + ((("event", etkinlik_gonder),) if "etkinlik:" + g["name"] in GONDER else ()):
        for p in (g.get(kind) if isinstance(g.get(kind), list) else [g[kind]] if kind in g else []):
            try: f(g["app"], p)
            except (Err, StopIteration, KeyError, requests.exceptions.RequestException) as x: FAIL.append(kind); print(" HATA", kind, repr(x)[:3200], flush=True)
print("BITTI, hata:", FAIL); sys.exit(1 if FAIL else 0)
