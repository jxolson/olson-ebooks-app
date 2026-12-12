# Olson EBooks

A private Calibre-Web library and offline reader for macOS, iPhone/iPad, and Windows.

## Try the preview

Open the latest successful [Preview builds workflow run](https://github.com/jxolson/olson-ebooks-app/actions/workflows/build.yml) and download your platform’s artifact. GitHub may require you to sign in. If GitHub supplies an outer artifact ZIP, extract it first.

| Platform | What to open |
| --- | --- |
| **macOS** | Extract `Olson-EBooks-macOS.zip` and move **Olson EBooks.app** into Applications. This preview is ad-hoc signed, not notarized. If Gatekeeper blocks it, verify that it came from this repository, then check **System Settings → Privacy & Security → Open Anyway** after trying to open it. Organization policy may prevent this override. |
| **Windows 10/11 x64** | Extract `Olson-EBooks-Windows-x64.zip` and run `olson_ebooks.exe` from the extracted folder; keep the DLLs and `data` beside it. If SmartScreen flags the unsigned preview, verify its source before using **More info → Run anyway**. Install the current [Visual C++ x64 redistributable](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist) if Windows reports missing VC runtime DLLs. |
| **iPhone/iPad** | [Install through TestFlight](docs/TESTFLIGHT.md#invite-and-install) once a build is available and you have an invitation. The preview workflow’s unsigned IPA is **not directly installable**. For local development, open `ios/Runner.xcworkspace` in Xcode on a Mac after running `flutter pub get` and `flutter build ios --no-codesign`. In the Runner target, choose your Apple development team under **Signing & Capabilities**, use a unique bundle ID if needed, select your connected device, and press Run. Enable Developer Mode if prompted. |

1. Connect the device to your home network or Tailscale. On iPhone/iPad, allow **Local Network** access when asked.
2. In **Connect to server**, use `http://192.168.6.150:8083` or the Calibre-Web host’s Tailscale IP or MagicDNS name and port, then enter the account you use on its website. Use plain HTTP only on a trusted network; choose HTTPS when your server offers it. Credentials are stored in the operating system's secure storage.
3. Browse the collections your server exposes, search for a book, and choose a format. **Read** downloads an EPUB or PDF automatically. **Downloads** keeps local copies available without a network; progress is stored on that device.
4. **Send to Kindle / e-reader** uses Calibre-Web’s mail queue. Configure SMTP in Calibre-Web and an e-reader email address on the user profile. For Kindle, allow the SMTP sender in Amazon’s approved senders list. A queue confirmation doesn’t guarantee delivery. **Share / Open in…** uses the system share sheet (choose Books on iPad if offered); desktop also offers **Save as…**.

## Develop

Use Flutter **3.44.3**, plus Xcode for Apple targets or Visual Studio with **Desktop development with C++** for Windows. Linux is available for development; on Ubuntu install `clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libsecret-tools` and run an unlocked Secret Service keyring.

```sh
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter run -d linux # or macos, windows, or a device ID from flutter devices
```

To try a local catalog without Calibre-Web, install Pillow, put public-domain EPUBs named `1342.epub`, `11.epub`, `55.epub` and `84.epub` (Project Gutenberg IDs) in a fixture directory, and run `python tool/demo_server.py /path/to/fixtures`. Optionally include a `1342.pdf` to test the PDF reader. Connect the app to `http://127.0.0.1:8083` with empty credentials. The demo never sends mail.
