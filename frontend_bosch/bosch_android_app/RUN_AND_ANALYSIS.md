# BoschWebViewMeasure — To‘liq tahlil + Run qo‘llanma (1 fayl)

Bu hujjat `bosch_android_app/` loyihasini (Android Kotlin, minSdk 26) to‘liq tahlil qiladi va Android Studio’da qanday ishga tushirishni bosqichma-bosqich yozadi.

---

## 1) Maqsad (GOAL)

Real Android app:

- Bosch lazer qurilmasiga **Bluetooth Classic (RFCOMM/SPP)** orqali ulanadi
- Qurilmadan kelayotgan o‘lchovlarni **real-time** o‘qiydi
- Telefon kamerasi bilan xona rasmini oladi
- Ham o‘lchov, ham rasmni **WebView** ichidagi HTML/JS UI’ga uzatadi
- WebView ichida JS:
  - `updateMeasure(valueMm)` → 2D/3D (yoki 2D) render yangilanadi
  - `setRoomImage(imagePathOrDataUrl)` → rasm ko‘rsatiladi

**Data Flow**:

Bosch device → Bluetooth RFCOMM InputStream → Android app (Kotlin) → `webView.evaluateJavascript(...)` → JS (`updateMeasure`) → Canvas/3D yangilanadi.

---

## 2) Folder tuzilmasi (nima qayerda)

Loyiha root:

- `bosch_android_app/settings.gradle.kts` — modulni ulaydi (`:app`)
- `bosch_android_app/app/build.gradle.kts` — Android Gradle konfiguratsiya (minSdk 26, target/compile 35)
- `bosch_android_app/app/src/main/AndroidManifest.xml` — permissionlar + FileProvider
- `bosch_android_app/app/src/main/res/layout/activity_main.xml` — UI (3ta button + WebView)
- `bosch_android_app/app/src/main/java/.../MainActivity.kt` — WebView bridge, permission, UI action
- `bosch_android_app/app/src/main/java/.../BoschBluetoothManager.kt` — Bluetooth Classic RFCOMM manager (real)
- `bosch_android_app/app/src/main/assets/index.html` — WebView UI + JS callbacklar

---

## 3) Android UI qanday ishlaydi

`activity_main.xml`:

- `Connect Bosch`:
  - permission tekshiradi
  - paired + scan’dan topilgan device’larni dialogda ko‘rsatadi
  - tanlangan device’ga `bluetooth.connect(device)` qiladi

- `Capture Image`:
  - kamera permissionini tekshiradi
  - `TakePicture()` bilan rasm oladi
  - rasmni base64 qilib WebView’ga `setRoomImage('data:image/jpeg;base64,...')` sifatida yuboradi

- `Start Measurement`:
  - permission tekshiradi
  - `bluetooth.startMeasurement()` chaqiradi (reader loop boshlaydi)

WebView:

- `file:///android_asset/index.html` ni yuklaydi
- JS yoqilgan
- `AndroidBridge` nomli `JavascriptInterface` mavjud (`index.html` dan “Connect” bosilganda Android tomonda connect trigger qilishi mumkin)

---

## 4) Bluetooth (CRITICAL) tahlili — REAL RFCOMM/SPP

Fayl: `app/src/main/java/com/example/boschwebviewmeasure/BoschBluetoothManager.kt`

### 4.1. Ulanish (RFCOMM)

- `BluetoothAdapter.getDefaultAdapter()` orqali Classic adapter olinadi
- `device.createRfcommSocketToServiceRecord(SPP_UUID)` ishlatiladi
- SPP UUID: `00001101-0000-1000-8000-00805F9B34FB`
- `socket.connect()` dan keyin `socket.inputStream` o‘qishga tayyor

### 4.2. O‘qish (real-time)

- O‘qish **background thread** (Coroutines `Dispatchers.IO`) da ishlaydi
- `InputStream.read(buffer)` doimiy loop
- Har kelgan `chunk`:
  - `_raw.emit(chunk)` (xom datani ham uzatsa bo‘ladi)
  - `MeasurementParser.tryParseMm(chunk)` → mm bo‘lsa `_measurementsMm.emit(mm)`

### 4.3. Parse (muammo bo‘lishi mumkin)

Parser hozir:

- ASCII text ichidan `1234 mm`, `123 cm`, `1.23 m` formatlarini ushlashga urinadi
- Unit bo‘lmasa, `(\d{2,6})` birinchi raqam blokini mm deb qabul qiladi

**Muhim**: Bosch qurilmalari modeliga qarab:

- ba’zilari Classic SPP stream beradi (bu kod mos bo‘lishi mumkin)
- ko‘pchiligi esa **BLE** yoki **proprietary binary** protokol ishlatadi → bunday holatda bu parser mos kelmaydi va o‘lchovlar chiqmaydi

Bu “simulyatsiya” emas — real stream o‘qiladi. Lekin format mos bo‘lmasa parse bo‘lmaydi.

### 4.4. Scan / Device list

- `getBondedDevices()` → paired device’lar
- `startDiscovery()` → Classic discovery
- BroadcastReceiver:
  - `BluetoothDevice.ACTION_FOUND` → device topilganda `devicesFound` flow’iga qo‘shiladi
  - `BluetoothAdapter.ACTION_DISCOVERY_FINISHED`

### 4.5. Reconnect va error handling

- connect xato bo‘lsa `scheduleReconnect(device)` backoff bilan urinadi
- read loop uzilib qolsa:
  - status “Disconnected”
  - reconnect schedule qilinadi

---

## 5) Camera tahlili — REAL capture

Fayl: `MainActivity.kt`

- `ActivityResultContracts.TakePicture()` ishlatiladi
- Rasm `getExternalFilesDir(null)/Pictures/...jpg` ga yoziladi
- `FileProvider` orqali URI beriladi:
  - Manifest: `${applicationId}.fileprovider`
  - Paths: `res/xml/file_paths.xml`

So‘ng rasm `contentResolver.openInputStream(uri)` bilan o‘qilib base64 qilinadi va JS’ga uzatiladi.

---

## 6) WebView / JS integratsiya (bridge)

Fayl: `MainActivity.kt`

- `webView.evaluateJavascript("window.updateMeasure && window.updateMeasure(mm);", null)`
- `webView.evaluateJavascript("window.setRoomImage && window.setRoomImage('data:image/jpeg;base64,...');", null)`

Fayl: `app/src/main/assets/index.html`

JS taraf:

- `window.updateMeasure = function(valueMm) { ... }`
- `window.setRoomImage = function(dataUrlOrPath) { ... }`

Hozir demo:

- `updateMeasure` → ekranga mm chiqadi + canvas’da oddiy chiziq render (sizning 2D/3D logikangizni shu joyga qo‘shasiz)

---

## 7) Permissions (runtime)

Manifestda:

- `CAMERA`
- Android 12+:
  - `BLUETOOTH_SCAN` (`neverForLocation` flag bilan)
  - `BLUETOOTH_CONNECT`
- Android 11 va past:
  - `ACCESS_FINE_LOCATION` (discovery uchun)
  - legacy `BLUETOOTH`, `BLUETOOTH_ADMIN` (maxSdk 30)

Runtime:

- `Connect Bosch` bosilganda permission yetishmasa so‘raydi
- `Capture Image` bosilganda camera permission so‘raydi
- rad etilsa: toast + “Open Settings” dialog

---

## 8) Run qilish (Android Studio’da)

### 8.1. Talablar

- Android Studio (yangiroq versiya)
- JDK 17 (Android Studio ichida bor)
- Telefon (Android 8.0+ / API 26+) yoki emulator
  - **Bluetooth Classic** test uchun real telefon kerak (emulatorda Bluetooth ishlamaydi)

### 8.2. Projectni ochish

1. Android Studio → **Open** (yoki **File → Open**)
2. Papka tanlang: `bosch_android_app/`
3. Gradle Sync tugashini kuting

### 8.3. Telefonda tayyorlash

1. Telefon Bluetooth’ni yoqing
2. Bosch qurilmani yoqing
3. Telefon Bluetooth settings’dan Bosch’ni topib **Pair** qiling
   - Muhim: bu app device’ni dialogda ko‘rsatishi uchun paired bo‘lishi yordam beradi

### 8.4. Ishga tushirish

1. Telefonni USB bilan ulang (USB debugging yoqilgan bo‘lsin)
2. Android Studio → Run (▶)
3. App ochilgach:
   - `Connect Bosch` → device tanlang → ulanganini toast/status ko‘rsatadi
   - `Start Measurement` → reader loop ishga tushadi
   - `Capture Image` → rasm oling, rasm WebView’da chiqadi

### 8.5. WebView ichida “Connect”

`index.html` tepasida “Connect” tugmasi bor:

- bosilsa `AndroidBridge.requestConnect()` → Android tomonda `btnConnect.performClick()` ishlaydi

---

## 9) Troubleshooting (eng ko‘p uchraydigan muammolar)

### 9.1. Device topilmayapti

- Avval Bluetooth settings’da Pair qiling
- Android 12+ bo‘lsa:
  - `BLUETOOTH_SCAN` va `BLUETOOTH_CONNECT` permission berilganini tekshiring
- Android 11 va past:
  - Location (ACCESS_FINE_LOCATION) permission kerak bo‘lishi mumkin

### 9.2. Connect bo‘lmayapti / “Connect error”

Ko‘p sabab:

- Qurilma **Classic RFCOMM/SPP** emas (BLE bo‘lishi mumkin)
- Device bir vaqtning o‘zida boshqa app bilan ulangan
- Pair qayta qilish kerak (unpair/pair)

### 9.3. Connect bo‘ldi, lekin o‘lchovlar chiqmayapti

Bu odatda **protocol mismatch**:

- Qurilma binary paket yuboradi yoki BLE characteristic orqali yuboradi
- Parser ASCII raqam topolmayapti

**YeChIM**:

- Qaysi Bosch model ekanini ayting (aniq model nomi)
- Agar sizda real “raw bytes” log kerak bo‘lsa, `_raw` flow’dan log chiqarib protokolni aniqlab parser yozamiz

### 9.4. Kamera ishlamadi

- CAMERA permissionni bering
- App settings’dan permission tekshiring

---

## 10) Real “Production Ready” uchun keyingi majburiy ishlar (tavsiya)

Bu scaffold ishlaydi, lekin production darajaga chiqarish uchun odatda quyilar qo‘shiladi:

- Bosch modeliga mos **aniq protokol parser**
- Agar device BLE bo‘lsa: BLE stack (`BluetoothLeScanner`, GATT, characteristics) ga o‘tish
- UI’da connection status’ni doimiy ko‘rsatish (TextView/Chip)
- Foreground service (uzoq o‘qish uchun) + notification (real production)
- Logging + crash monitoring
- WebView security hardening (faqat local asset)

---

## 11) Tez tekshiruv — minimal “is working” criteria

- App run bo‘ladi (Android Studio)
- WebView `index.html` ochiladi
- `Capture Image` → rasm WebView’da ko‘rinadi
- Classic SPP stream beradigan Bosch device bo‘lsa:
  - `Connect Bosch` → ulanadi
  - `Start Measurement` → real-time mm qiymatlar `updateMeasure` orqali ekranga chiqadi

---

## 12) Savol (sizdan kerak bo‘ladigan 1ta ma’lumot)

Bosch qurilma **aniq model nomi**ni yozing (masalan: “GLM 50 C”, “GLM 120 C”, “PLR ...”).

Shunga qarab:

- Classic SPP bo‘lsa parserni 100% moslab beraman
- BLE bo‘lsa BLE implementatsiyani (GATT) “REAL working” qilib o‘zgartirib beraman

