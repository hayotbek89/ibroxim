# bosch_flutter_app — Flutter port (Classic + BLE)

Asl loyiha `bosch_android_app/` (Kotlin + WebView) ning to'liq Flutter porti.
**Endi barcha turdagi Bluetooth qurilmalariga ulanadi** — Classic RFCOMM/SPP
ham, Bluetooth Low Energy (BLE / GATT) ham bir xil UI orqali.

---

## 1) Qo'llab-quvvatlanadigan Bluetooth turlari

| Tur | Qachon ishlatiladi | Paket | Platforma |
| --- | --- | --- | --- |
| **Classic RFCOMM/SPP** | Eski Bosch modellari (ba'zi GLM serial-over-BT yuboradiganlar) | `flutter_bluetooth_serial` | Faqat Android |
| **BLE (GATT)** | Ko'pchilik zamonaviy Bosch qurilmalari (GLM 50-27 CG, GLM 100-25, PLR serial.) | `flutter_blue_plus` | Android + iOS |

Device picker **ikkala turni bir vaqtda skanerlaydi** — ro'yxatda har bir
qurilma yonida `SPP` yoki `BLE` badge ko'rinadi, paired Classic va allaqachon
ulangan BLE qurilmalar avval ko'rsatiladi.

---

## 2) Papka strukturasi

```
bosch_flutter_app/
├── pubspec.yaml
├── README.md
├── android/app/src/main/AndroidManifest.xml      # Classic + BLE permissionlari
├── ios/Runner/Info.plist.snippet.xml             # iOS uchun qo'shiladigan kalitlar (BLE only)
└── lib/
    ├── main.dart
    ├── bluetooth/
    │   ├── bosch_device.dart                     # Classic+BLE unified abstraksiya
    │   ├── bosch_bluetooth_manager.dart          # ikkala transportni boshqaradi
    │   └── measurement_parser.dart               # ASCII + binary fallback parser
    ├── screens/
    │   └── home_screen.dart                      # 3 tugma + status/measure/image/canvas
    └── widgets/
        ├── device_picker_dialog.dart             # Classic + BLE birlashgan picker
        └── measurement_canvas.dart               # 2D preview (CustomPainter)
```

---

## 3) Kotlin → Dart xaritasi

| Kotlin fayli | Flutter ekvivalenti |
| --- | --- |
| `MainActivity.kt` | [lib/screens/home_screen.dart](lib/screens/home_screen.dart) |
| `BoschBluetoothManager.kt` | [lib/bluetooth/bosch_bluetooth_manager.dart](lib/bluetooth/bosch_bluetooth_manager.dart) |
| `MeasurementParser` (ichki obyekt) | [lib/bluetooth/measurement_parser.dart](lib/bluetooth/measurement_parser.dart) |
| `activity_main.xml` (3 tugma + WebView) | [lib/screens/home_screen.dart](lib/screens/home_screen.dart) |
| `assets/index.html` (val + img + canvas) | [lib/widgets/measurement_canvas.dart](lib/widgets/measurement_canvas.dart) + home_screen kartochkalari |
| `device picker` dialog | [lib/widgets/device_picker_dialog.dart](lib/widgets/device_picker_dialog.dart) |
| `AndroidManifest.xml` permissionlari | [android/app/src/main/AndroidManifest.xml](android/app/src/main/AndroidManifest.xml) |
| — (yangi) | [lib/bluetooth/bosch_device.dart](lib/bluetooth/bosch_device.dart) — Classic+BLE abstraksiyasi |

---

## 4) Connect va o'lchov oqimi

```
[startDiscovery()]
    ├── Classic: FlutterBluetoothSerial.startDiscovery()  ──┐
    └── BLE:     FlutterBluePlus.startScan()                │
                                                             ▼
                                             devicesFound (BoschDevice stream)
                                                             │
                                                             ▼
                                                 Device Picker Dialog
                                                             │
                                                             ▼
                                                       connect(device)
                                                   ┌──────────┴──────────┐
                                                   │                     │
                                                   ▼                     ▼
                                        Classic: RFCOMM/SPP        BLE: GATT
                                        BluetoothConnection        device.connect()
                                        .toAddress(MAC)            requestMtu(185)
                                                   │                     │
                                                   ▼                     ▼
                                        input.listen(bytes)     discoverServices()
                                                                  for each notify
                                                                  char: setNotifyValue
                                                                  + lastValueStream
                                                   │                     │
                                                   └──────────┬──────────┘
                                                              ▼
                                              MeasurementParser.tryParseMm()
                                                              │
                                                              ▼
                                                measurementsMm (int stream)
                                                              │
                                                              ▼
                                                     setState(_lastMm)
                                                              │
                                                              ▼
                                                Flutter UI (kartochka + canvas)
```

### BLE strategiyasi

Bosch modeliga qarab GATT xizmat/xarakteristika UUID'lari har xil. Shu sababli
manager hech qanday UUID'ni hard-code qilmaydi — `discoverServices()` qaytargan
**barcha** xarakteristikalarga qarab `notify` yoki `indicate` xususiyatiga ega
bo'lganlariga **hammasiga** birdaniga obuna bo'ladi. Kelgan baytlar avtomatik
ravishda parserga uzatiladi.

### Parser

[measurement_parser.dart](lib/bluetooth/measurement_parser.dart) tartib bilan:

1. ASCII + unit — `"1234 mm"`, `"123 cm"`, `"1.23 m"`
2. ASCII toza raqam (2..6 ta raqam)
3. **Yangi**: Binary Little-Endian `float32` (meter → mm va to'g'ridan-to'g'ri
   mm) sliding window — BLE qurilmalari uchun
4. **Yangi**: Binary LE `uint32` va `uint16` (mm) sliding window

Qabul qilinadigan diapazon: **10..200000 mm** (10 mm dan 200 m gacha).

Agar qurilma o'z framing'ini ishlatadigan bo'lsa (header + length + CRC),
`_raw` streamidan baytlarni log qilib, model-specific parser yozing.

---

## 5) Permissionlar

### Android ([AndroidManifest.xml](android/app/src/main/AndroidManifest.xml))

- `CAMERA`
- **Android 12+ (SDK 31+)**:
  `BLUETOOTH_SCAN` (neverForLocation), `BLUETOOTH_CONNECT`, `BLUETOOTH_ADVERTISE`
- **Android 11 va undan past**: `BLUETOOTH`, `BLUETOOTH_ADMIN`,
  `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION` (BLE scan uchun shart edi)
- `uses-feature` `bluetooth_le` (required=false — BLE bo'lmagan qurilmada ham
  ilova ishlaydi, faqat Classic bilan)

### iOS ([ios/Runner/Info.plist.snippet.xml](ios/Runner/Info.plist.snippet.xml))

Info.plist'ga qo'shiladigan kalitlar: `NSBluetoothAlwaysUsageDescription`,
`NSBluetoothPeripheralUsageDescription`, `NSCameraUsageDescription`,
`NSLocationWhenInUseUsageDescription`.

> iOS'da **Classic RFCOMM/SPP yo'q** (faqat MFi sertifikatli qurilmalarda).
> iOS'da faqat BLE ishlaydi.

Runtime permissionlar [permission_handler](https://pub.dev/packages/permission_handler) orqali — ilova ochilishda emas, kerak bo'lganda so'raladi (Connect yoki Capture tugmasi bosilganda).

---

## 6) Ishga tushirish

```bash
cd bosch_flutter_app
flutter create .      # platform skaffoldini bir marta to'ldirish
flutter pub get
flutter run           # real telefonda (Classic+BLE uchun)
```

> **Diqqat**: `flutter create .` [android/app/src/main/AndroidManifest.xml](android/app/src/main/AndroidManifest.xml)
> ni **qayta yozib yuborishi** mumkin. Shundan keyin repo ichidagi
> manifestni namuna qilib CAMERA + BLUETOOTH_* permissionlarini qayta qo'shing
> (yoki git orqali restore qiling).

### Minimal talablar

- Flutter 3.19+
- Android: 8.0+ (API 26+). Emulator'da Classic RFCOMM ishlamaydi, BLE ham
  odatda yo'q — **real telefon** kerak.
- iOS: 12+ (BLE uchun).

### Ilova ichida

1. **Connect Bosch** → dialogda `SPP` va `BLE` badge'lar bilan qurilmalar ro'yxati.
   Keraklisini tanlang (paired Classic yoki topilgan BLE).
2. **Capture Image** → kamera ochiladi, rasm kartochkaga chiqadi.
3. **Start Measurement** →
   - Classic bo'lsa: input stream listen boshlaydi
   - BLE bo'lsa: barcha notify/indicate xarakteristikalariga obuna bo'ladi
   - Kelgan baytlardan mm qiymat aniqlansa — UI real-time yangilanadi.
4. **Disconnect** (AppBar) → ulanishni uzadi.

---

## 7) Reconnect va xatolar

- `attempt²` backoff (max 30 s) bilan Kotlin versiyasidek avtomatik qayta ulanish.
- BLE tomonda `connectionState` stream orqali ham disconnect aniqlanadi.
- `readerActive` bayrog'i takroriy listenerlardan himoya.
- Status xabarlari `status` streamga chiqadi va SnackBar'da ko'rinadi.

---

## 8) Nimalar porting qilinmagan (ataylab)

- **WebView + `AndroidBridge` bridge** — native Flutter UI.
- **`FileProvider` / `file_paths.xml`** — `image_picker` o'zi uri grantini boshqaradi.
- **ViewBinding, themes.xml, strings.xml** — Flutter `ThemeData`ga ko'chirilgan.

---

## 9) Root'dagi `index.html` (Bittada Zamer, Three.js 3D)

Bu Android ilovaga bog'liq emas — alohida web UI (3713 qator, Three.js 3D).
Agar Flutter ichida ham shuni WebView bilan ko'rsatmoqchi bo'lsangiz:

```yaml
dependencies:
  webview_flutter: ^4.10.0
```

Keyin `home_screen.dart`da `WebViewController`ni `loadFlutterAsset('assets/index.html')`
bilan yuklab, `measurementsMm` streamida `controller.runJavaScript('window.updateMeasure($mm)')`
chaqirasiz.

---

## 10) Hozir nima "Ishlaydi" deb hisoblanadi

- [x] Classic RFCOMM SPP qurilmalarni skaner qilish va ulanish (Android)
- [x] BLE qurilmalarini skaner qilish va ulanish (Android, iOS)
- [x] Ikkala turdagi qurilmalarni bir dialogda ko'rsatish
- [x] BLE tomonda barcha notify characteristics'ga obuna
- [x] ASCII + binary (float32 / uint32 / uint16) parser
- [x] Kamera rasmini olish va ekranga chiqarish
- [x] Reconnect backoff (attempt²)
- [x] Runtime permissionlar (Android 12+ va Android 11- ikkalasi)
