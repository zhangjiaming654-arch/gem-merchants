# Building Gem Merchants

Use a short checkout path on Windows. The release was built with Godot 4.7.2 Standard, matching export templates, Rust 1.98, Python 3.14 and PowerShell. The commands assume the Godot console binary is on PATH as `godot` and the working directory is the repository root.

## Windows x64

1. Import `game/project.godot` in Godot. The Windows executable embeds the game resources. The two strongest opponents and the probability estimator also require a sibling `backend` directory.
2. Build the four Rust executables and copy their model files.

```powershell
python tools/build_windows.py
godot --headless --path game --import
godot --headless --path game --export-release "Windows Desktop" ../build/windows/GemMerchants.exe
```

3. For the portable runtime, extract the Windows release to a temporary folder. Copy `backend/python` and `backend/mentor/onnxruntime` into the matching folders under `build/windows/backend`. This preserves the bundled dependency notices. The published runtime uses Python 3.14.7, NumPy 2.5.5 and ONNX Runtime 1.24.4 with DirectML.
4. Alternatively, prepare a Windows x64 embeddable Python 3.14 distribution with `python.exe` directly inside `backend/python`. Install NumPy into its `packages` directory with a matching Python installation. Add `packages`, `DLLs` and `python314.zip` to `python314._pth`. Install the matching `onnxruntime-directml` package under `backend/mentor` for acceleration. The inference script falls back to NumPy if the provider is unavailable.
5. Copy `game/licenses` next to the executable. Distribute the entire `build/windows` folder together.

When running from the Godot editor, the game resolves the backend relative to the editor executable. Use the exported executable for full AI integration tests.

## Android ARM64

Use a Windows host with JDK 17, the Android SDK, NDK r28c, and Android export templates configured in Godot. Download the [ONNX Runtime Android 1.23.2 AAR](https://repo.maven.apache.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/1.23.2/onnxruntime-android-1.23.2.aar). The build script verifies its SHA-256 digest.

```powershell
rustup target add aarch64-linux-android
$env:ANDROID_NDK_HOME = "C:\Android\android-ndk-r28c"
python tools/build_android.py .\onnxruntime-android-1.23.2.aar
godot --headless --path build/android --export-release Android ../unsigned.apk
```

The script combines the shared game files with `android/overlay`, embeds both ONNX graphs into the Rust library and bundles the ARM64 ONNX runtime. Make changes in the source directories. The script regenerates the output project. A Windows host running this Android project cannot use the ARM64 library directly. The Windows desktop project lives in `game`.

Use Android SDK Build Tools to align and sign the exported APK with your own keystore. Keep the keystore outside this repository.

```powershell
zipalign -P 16 -f 4 build/unsigned.apk build/aligned.apk
apksigner sign --ks $env:ANDROID_KEYSTORE --out build/GemMerchants.apk build/aligned.apk
apksigner verify --verbose build/GemMerchants.apk
zipalign -c -P 16 4 build/GemMerchants.apk
```

## Smoke tests

The following checks use isolated settings. Run them in a fresh PowerShell session and close it afterward. The review test checks its sandbox directory name before writing test history.

```powershell
$base = Join-Path $PWD "build/card-five"
$env:APPDATA = "$base/app"
$env:LOCALAPPDATA = "$base/local"
$env:GEMMERCHANTS_CARD_CAPTURES = "$base/captures"
New-Item -ItemType Directory -Force $env:APPDATA,$env:LOCALAPPDATA,$env:GEMMERCHANTS_CARD_CAPTURES
$exe = (Resolve-Path "build/windows/GemMerchants.exe").Path
foreach ($check in @("", "--check-odds", "--check-tide")) {
    $argsList = @("--headless", "--", "--check-candidate")
    if ($check) { $argsList += $check }
    $process = Start-Process $exe -ArgumentList $argsList -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode) { throw "Game check failed $check" }
}
```

The candidate test checks menu levels, coaching and legal replies. The odds test covers hidden reservations, seat rotation and stale estimates. The review test exercises the timeline and local results. The additional scripts in `tests/` are development fixtures. The native duel and parity fixtures require a host build of the extension.
