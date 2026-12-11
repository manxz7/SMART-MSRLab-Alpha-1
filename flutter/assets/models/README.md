# Model YOLO untuk Live Scan Rak (TIDAK disimpan dalam Git)

Fail model tidak dimasukkan ke repo kerana repo ini awam dan model dilatih dengan
dataset SKU-110K (terma penggunaan penyelidikan). Simpan salinan di storan syarikat.

| Fail | Platform |
|---|---|
| `shelf_yolo11n.tflite` (~10 MB, FP32) | Android |
| `shelf_yolo11n.mlpackage.zip` (~5 MB) | iOS |

## Cara menjana semula (di Mac)
1. Muat turun `weights/sku110k-yolo11-n640.pt` dari Hugging Face:
   `chistopat/sku110k-yolo11-object-detector`
2. Python 3.11 + `ultralytics==8.3.*`, `tensorflow<2.20`, `onnx2tf`, `ai-edge-litert`:
   ```
   yolo export model=sku110k-yolo11-n640.pt format=coreml imgsz=640 nms=True
   yolo export model=sku110k-yolo11-n640.pt format=tflite imgsz=640
   ```
3. Zip folder `.mlpackage` → `shelf_yolo11n.mlpackage.zip`; salin fail `_float32.tflite`
   sebagai `shelf_yolo11n.tflite` ke folder ini.

⚠️ Lesen: Ultralytics (AGPL-3.0) + SKU-110K — untuk staging/ujian sahaja. Sebelum
dijual kepada client, beli lesen Ultralytics Enterprise atau tukar ke model komersial.
