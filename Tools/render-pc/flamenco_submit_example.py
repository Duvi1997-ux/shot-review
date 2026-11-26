# Working reference (2026-11-25): Shaman upload + simple-blender-render job + progress polling
# against render-pc. Usage: python3 -I flamenco_submit_example.py <file.blend> <job-name> <frames e.g. 1-1200> <chunk>
import hashlib, json, sys, time, urllib.request, os
M = "http://render-pc:8080"
def call(method, path, body=None, raw=None):
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    req = urllib.request.Request(M + path, data=data, method=method,
        headers={"Content-Type": "application/octet-stream" if raw is not None else "application/json"})
    with urllib.request.urlopen(req, timeout=600) as r:
        t = r.read().decode(); return json.loads(t) if t.strip().startswith(("{","[")) else t
blend, jn, frames, chunk = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
t_up = time.time()
b = open(blend, "rb").read(); sha, size = hashlib.sha256(b).hexdigest(), len(b); name = os.path.basename(blend)
spec = [{"sha": sha, "size": size, "path": name}]
if call("POST", "/api/v3/shaman/checkout/requirements", {"files": spec})["files"]:
    call("POST", f"/api/v3/shaman/files/{sha}/{size}", raw=b)
cp = call("POST", "/api/v3/shaman/checkout/create", {"files": spec, "checkoutPath": f"claude-test/{jn}"})["checkoutPath"]
print(f"upload {size/1e6:.1f} MB in {time.time()-t_up:.1f}s", flush=True)
job = call("POST", "/api/v3/jobs", {"name": jn, "type": "simple-blender-render", "priority": 50, "submitter_platform": "darwin",
    "settings": {"frames": frames, "chunk_size": chunk, "render_output_root": "D:/Flamenco/renders", "add_path_components": 0,
        "render_output_path": f"D:/Flamenco/renders/{jn}/{{timestamp}}/######", "blendfile": "{jobs}/" + cp + "/" + name,
        "fps": 24.0, "format": "PNG", "image_file_extension": ".png", "has_previews": False, "scene": "Scene"},
    "metadata": {"project": "Blowzer Gift Ad"}, "storage": {"shaman_checkout_id": cp}})
jid = job["id"]; t0 = time.time(); print("job", jid, job["settings"]["render_output_path"], flush=True)
seen = {}
while True:
    j = call("GET", f"/api/v3/jobs/{jid}")
    for t in call("GET", f"/api/v3/jobs/{jid}/tasks")["tasks"]:
        if t["status"] != seen.get(t["name"]):
            seen[t["name"]] = t["status"]
            if t["status"] in ("active", "completed", "failed"): print(f"{time.time()-t0:6.0f}s  {t['name']}: {t['status']}", flush=True)
    if j["status"] in ("completed", "failed", "canceled"): break
    time.sleep(3)
print(f"JOB {j['status']} total {time.time()-t0:.0f}s", flush=True)
