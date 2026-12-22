# Local builds (Linux / WSL)

Use Theos, a compatible Linux iOS cross-toolchain, an appropriately obtained
iOS 9.3 SDK for armv7 or SDK 16.5 for the separate rootless target, Python 3
with Pillow, and rsvg-convert. The included `.github/workflows/build.yml`
describes the build prerequisites and SDK compatibility patches. It can also be
used in a GitHub repository with Actions enabled.

1. Extract the complete Mbed TLS 3.6.7 release into `vendor/mbedtls`, retaining
   its license. Rename `include/mbedtls/mbedtls_config.h` to
   `mbedtls_config_default.h`, then copy `vendor/mbedtls_config_ios6.h` to
   `include/mbedtls/mbedtls_config.h`.
2. Extract [libwebp 1.6.0](https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.6.0.tar.gz) into `vendor/libwebp`, retaining `COPYING`, `PATENTS` and `AUTHORS`.
   Fetch https://curl.se/ca/cacert.pem into `Resources/cacert.pem`; preserve
   its Mozilla/MPL-2.0 notice.
3. Optionally prepare service configuration as below, then run
   `python3 tools/gen_assets.py Resources`.
4. Create `Resources/licenses` and copy LICENSE, THIRD-PARTY-NOTICES.md,
   `vendor/mbedtls/LICENSE` and `vendor/PSTCollectionView/LICENSE` there using
   distinct filenames, as in the GitHub workflow:

   ```sh
   mkdir -p Resources/licenses
   cp LICENSE Resources/licenses/Tubie-LICENSE.txt
   cp THIRD-PARTY-NOTICES.md Resources/licenses/THIRD-PARTY-NOTICES.txt
   cp vendor/mbedtls/LICENSE Resources/licenses/mbedtls-LICENSE.txt
   cp vendor/PSTCollectionView/LICENSE Resources/licenses/PSTCollectionView-LICENSE.txt
   cp vendor/libwebp/COPYING Resources/licenses/libwebp-LICENSE.txt
   cp vendor/libwebp/PATENTS Resources/licenses/libwebp-PATENTS.txt
   cp vendor/libwebp/AUTHORS Resources/licenses/libwebp-AUTHORS.txt
   ```
5. Set `THEOS`, then run `make clean package FINALPACKAGE=1`.
   Use `THEOS_PACKAGE_SCHEME=rootless` only for the separate modern target.

The first release of this fork is 0.5.8. Both package targets use
`com.minhtridotnet.tubie` and produce a `.deb` in `packages/`. The GitHub
workflow additionally creates `Tubie-0.5.9.ipa` and `Tubie-0.5.9-arm64.ipa` for the current release.

## Service configuration

The public source and CI packages use empty credential defaults. Browsing and
the local library can be used without an account. To sign in with your own
authorized Google limited-input device-flow client, enter its matching OAuth
client ID and secret in Settings > Account. The app stores them in the device
Keychain.

For a private build with built-in YouTube TV device-flow credentials, copy
`Config/TBServiceConfig.example.h` to `Config/TBServiceConfig.h` and fill in the
matching client ID and secret. The optional InnerTube API key is used for the
TV sign-in QR image. Device code sign-in can proceed without the QR image.
The private header is ignored by Git and by `tools/gh-push.ps1`. Keep it off
shared repositories and keep configured builds private because embedded values
can be extracted from the application binary. Account tokens and cookies
belong in the app's account storage.

The existing `TUBIE_GOOGLE_CLIENT_SECRET` Makefile variable is an optional
private-build input that supplies a missing secret for a saved custom client ID.
The GitHub workflow leaves it empty and checks out only public configuration.

The optional `tools/ytresolve.py` helper uses a separately installed yt-dlp;
its documentation describes setup and the `YTRESOLVE_KEY` environment variable.
The source snapshot excludes account data, device configuration, helper
secrets, videos and compiled packages.
