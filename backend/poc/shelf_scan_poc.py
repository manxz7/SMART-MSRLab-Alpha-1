"""
Bukti konsep: Scan rak kedai → kotak setiap produk → nama + status halal JAKIM.

Aliran (sama seperti yang dirancang untuk app realtime):
  1. YOLO11 (dilatih dengan SKU-110K) cari kotak setiap produk di rak
  2. Setiap kotak di-crop dan dihantar ke /scan-image di server
     (Qwen3-VL baca brand/nama → padan dengan DB JAKIM — logik sama seperti app)
  3. Lukis label pada gambar: hijau = ada dalam JAKIM, oren = tidak dijumpai

Cara guna (dari folder backend/poc):
    .venv/bin/python shelf_scan_poc.py images/rak_teh_kopi.jpg
    .venv/bin/python shelf_scan_poc.py images/rak_gardenia.jpg --max 40 --conf 0.35

Hasil disimpan di out/<nama>_labelled.jpg dan out/<nama>_results.json
Nota lesen: YOLO (Ultralytics, AGPL-3.0) dan model SKU-110K (lesen dataset penyelidikan)
hanya untuk ujian/staging. Production perlu lesen komersial atau model lain (cth. RF-DETR).
"""
import argparse
import io
import json
import os
import time
import urllib.request
import uuid
import warnings
from concurrent.futures import ThreadPoolExecutor

warnings.filterwarnings("ignore")
from PIL import Image, ImageDraw, ImageFont  # noqa: E402
from ultralytics import YOLO  # noqa: E402

SERVER = os.environ.get("SMART_API", "https://halal-app.smartnode.my")
DEFAULT_MODEL = "weights/sku110k/weights/sku110k-yolo11-s640.pt"


def detect(model_path, image_path, conf, max_n):
    """Langkah 1: cari kotak produk. Pulangkan kotak terbesar dahulu."""
    model = YOLO(model_path)
    t = time.time()
    r = model.predict(image_path, conf=conf, imgsz=1024, max_det=500, verbose=False)[0]
    boxes = [tuple(map(int, b)) for b in r.boxes.xyxy.tolist()]
    boxes.sort(key=lambda b: (b[2] - b[0]) * (b[3] - b[1]), reverse=True)
    print(f"[1] YOLO: {len(boxes)} produk dikesan dalam {time.time() - t:.2f}s "
          f"(proses {min(len(boxes), max_n)} yang terbesar)")
    return boxes[:max_n]


def scan_crop(img, box):
    """Langkah 2: hantar satu crop ke server (Qwen + JAKIM)."""
    x1, y1, x2, y2 = box
    pad = int(0.06 * max(x2 - x1, y2 - y1))  # sedikit ruang supaya teks tepi tak terpotong
    crop = img.crop((max(0, x1 - pad), max(0, y1 - pad),
                     min(img.width, x2 + pad), min(img.height, y2 + pad)))
    if min(crop.size) < 160:  # crop kecil → besarkan supaya Qwen boleh baca
        s = 160 / min(crop.size)
        crop = crop.resize((int(crop.width * s), int(crop.height * s)))
    buf = io.BytesIO()
    crop.convert("RGB").save(buf, "JPEG", quality=90)

    boundary = uuid.uuid4().hex
    body = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; "
            f"filename=\"crop.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n").encode() \
        + buf.getvalue() + f"\r\n--{boundary}--\r\n".encode()
    req = urllib.request.Request(f"{SERVER}/scan-image", data=body, headers={
        "Content-Type": f"multipart/form-data; boundary={boundary}",
        # Cloudflare menyekat User-Agent lalai "Python-urllib" (HTTP 403)
        "User-Agent": "SMART-ShelfScan-PoC/1.0"})
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=90) as r:
            d = json.load(r)
    except Exception as e:  # noqa: BLE001
        return {"box": box, "error": str(e), "secs": time.time() - t}
    v = d.get("vision_result") or {}
    recs = d.get("halal_records") or []
    return {
        "box": box,
        "brand": (v.get("brand") or "").strip(),
        "product": (v.get("product") or "").strip(),
        "jakim": recs[0]["product_name"] if recs else None,
        "jakim_brand": recs[0]["brand"] if recs else None,
        "jakim_count": len(recs),
        "method": d.get("detection_method"),
        "secs": round(time.time() - t, 1),
    }


def draw(img, results, out_path):
    """Langkah 3: lukis kotak + label."""
    im = img.convert("RGB").copy()
    d = ImageDraw.Draw(im)
    fs = max(12, im.width // 70)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", fs)
    except OSError:
        font = ImageFont.load_default()
    for r in results:
        x1, y1, x2, y2 = r["box"]
        known = bool(r.get("brand")) and r["brand"].upper() not in ("UNKNOWN", "N/A")
        if r.get("jakim"):
            color, tag = (22, 163, 74), "HALAL"
        elif known:
            color, tag = (234, 120, 8), "?"
        else:
            color, tag = (120, 120, 120), ""
        d.rectangle(r["box"], outline=color, width=max(2, fs // 6))
        if not known:
            continue
        label = f"{r['brand']} {r['product']}".strip()[:28] + (f"  {tag}" if tag else "")
        tw = d.textlength(label, font=font)
        ty = max(0, y1 - fs - 6)
        d.rectangle((x1, ty, x1 + tw + 8, ty + fs + 6), fill=color)
        d.text((x1 + 4, ty + 2), label, fill="white", font=font)
    im.save(out_path, quality=92)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("--conf", type=float, default=0.35)
    ap.add_argument("--max", type=int, default=30, help="bilangan crop maksimum dihantar ke server")
    ap.add_argument("--workers", type=int, default=6)
    a = ap.parse_args()

    img = Image.open(a.image).convert("RGB")  # muat penuh ke memori (selamat untuk banyak thread)
    boxes = detect(a.model, a.image, a.conf, a.max)

    t = time.time()
    with ThreadPoolExecutor(a.workers) as ex:
        results = list(ex.map(lambda b: scan_crop(img, b), boxes))
    print(f"[2] Qwen + JAKIM: {len(results)} crop dalam {time.time() - t:.1f}s "
          f"({a.workers} serentak)")

    name = os.path.splitext(os.path.basename(a.image))[0]
    os.makedirs("out", exist_ok=True)
    draw(img, results, f"out/{name}_labelled.jpg")
    with open(f"out/{name}_results.json", "w") as f:
        json.dump(results, f, ensure_ascii=False, indent=1)

    halal = [r for r in results if r.get("jakim")]
    named = [r for r in results if r.get("brand") and r["brand"].upper() != "UNKNOWN"]
    print(f"[3] Dinamakan: {len(named)}/{len(results)} | Dipadan JAKIM: {len(halal)}/{len(results)}")
    print(f"    Gambar: out/{name}_labelled.jpg")
    for r in results:
        if r.get("brand"):
            j = f"→ JAKIM: {r['jakim']}" if r.get("jakim") else "→ (tiada padanan JAKIM)"
            print(f"    • {r['brand']} | {r['product']}  {j}")


if __name__ == "__main__":
    main()
