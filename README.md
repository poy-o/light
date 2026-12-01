# Light

Liquid glass sidebar, native passkeys support, redesigned UI. Built on [Chromium](https://github.com/chromium/chromium) (BSD-3-Clause).

> [!NOTE]
> Since native keychain access requires restricted apple entitlements, [**Lakr233/amfi-allow**](https://github.com/Lakr233/amfi-allow) is used to grant entitlements. Passkey support requires `./sign.sh`, as shown below.

## Building

1. Generate the build directory and compile `chrome`:
   ```bash
   gn gen out/Release_GN_arm64
   autoninja -C out/Release_GN_arm64 chrome
   ```

2. Ad-hoc sign the app (`out/Release_GN_arm64/Light.app`) with proper entitlements using this script:
   ```bash
   ./sign.sh
   ```

3. Launch:
   ```bash
   open out/Release_GN_arm64/Light.app
   ```
