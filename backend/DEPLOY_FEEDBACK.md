# Deploy: Modul Kenal Pasti Produk + Maklum Balas Pengguna

Server: `halal-app.smartnode.my` (backend FastAPI dalam Docker)
Anggaran masa: 5–10 minit. **Tiada** environment variable baru, **tiada** library baru.

## Apa yang berubah (`backend/api.py` sahaja)

| Perubahan | Kesan |
|---|---|
| `/scan-image`, `/scan-logo`, `/scan-premises` ditukar dari `async def` ke `def` | Server tidak lagi "beku" bila beberapa pengguna scan serentak |
| Prompt Qwen untuk produk dibaiki | Qwen jawab `UNKNOWN` bila tak boleh baca, bukan meneka nama brand |
| `/scan-image` ada medan tambahan `candidates`, `brand_found`, `suggested` | Medan lama (`halal_records` dll.) dikekalkan — app versi sekarang tidak terjejas |
| Endpoint baru `POST /identify-shelf` | Kenal pasti sehingga 12 crop produk serentak (Live Scan Rak) |
| Endpoint baru `GET /candidates` | Senarai produk JAKIM yang brand-nya sepadan, untuk pengguna pilih |
| Endpoint baru `POST /scan-feedback` | Simpan pilihan pengguna (untuk "melatih" sistem) |
| Jadual baru `scan_feedback` | **Dicipta automatik** semasa container start. Jadual `halal_products` tidak diubah |

## Langkah

```bash
cd /path/ke/backend
cp api.py api.py.backup-feedback
git pull origin master
docker compose up -d --build api
docker logs --tail 50 <nama_container_api>
```

## Cara sahkan berjaya

1. Log semasa start mengandungi: `[Feedback] Jadual scan_feedback sedia`
2. Uji senarai calon:
   ```bash
   curl "https://halal-app.smartnode.my/candidates?brand=Lipton&product=Ekstra%20Kaw"
   ```
   Jawapan ada `"brand_found": true` dan calon pertama `UNCANG TEKO TEH EXTRA STRONG EKSTRA KAW`.
3. `/scan-image` masih berfungsi dari app seperti biasa.

| Ralat dalam log | Punca / tindakan |
|---|---|
| `[Feedback] AMARAN: gagal sediakan jadual scan_feedback` | User DB tiada kebenaran `CREATE TABLE` — jalankan SQL dalam fungsi `_ensure_feedback_table()` secara manual |
| `[Candidates] fuzzy brand dilangkau` | Extension `pg_trgm` tiada. Sistem tetap berfungsi tanpa padanan ejaan hampir sama. Untuk aktifkan: `CREATE EXTENSION IF NOT EXISTS pg_trgm;` |

## Rollback

```bash
cp api.py.backup-feedback api.py
docker compose up -d --build api
```
Jadual `scan_feedback` boleh dibiarkan — ia tidak mengganggu versi lama.

## Data

Jadual `scan_feedback` menyimpan crop gambar produk (BYTEA) bersama pilihan pengguna.
Ia akan menjadi dataset syarikat untuk "ingatan gambar" (Fasa 2). Saiz anggaran ~50 KB setiap rekod.
