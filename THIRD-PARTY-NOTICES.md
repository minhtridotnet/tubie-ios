# Third-party notices

Tubie is licensed under the MIT License (see [LICENSE](LICENSE)). The following
components are distributed with built copies of Tubie under their respective
licenses. Upstream copyright notices are retained.

## PSTCollectionView

- Purpose: collection view implementation for iOS 5.
- Source: [PSTCollectionView](https://github.com/steipete/PSTCollectionView),
  commit `583d2e5e120d55252bb8c31c49db605668c5cfe8`.
- License: MIT. Copyright (c) 2012–2013 Peter Steinberger and contributors.
  `PSTCollectionViewLayout+Internals.h` carries Copyright (c) 2013 Scott Talbot.
- Location: `vendor/PSTCollectionView/`. The local compatibility changes are
  described in [UPSTREAM.txt](vendor/PSTCollectionView/UPSTREAM.txt).
- Full license: [vendor/PSTCollectionView/LICENSE](vendor/PSTCollectionView/LICENSE).

## Mbed TLS 3.6.7

- Purpose: TLS 1.2, cryptography and X.509 certificate processing.
- Source: [Mbed TLS 3.6.7](https://github.com/Mbed-TLS/mbedtls/releases/tag/mbedtls-3.6.7).
- License: Apache-2.0 OR GPL-2.0-or-later. Tubie uses the Apache-2.0 option.
  Copyright holders are identified in the upstream source files.
- Location: `vendor/mbedtls/`, populated with the release at build time.
  Tubie's build uses its own configuration and platform glue in
  `vendor/mbedtls_config_ios6.h` and `vendor/mbedtls_glue.c`.
- Full license: [Mbed TLS 3.6.7 LICENSE](https://github.com/Mbed-TLS/mbedtls/blob/mbedtls-3.6.7/LICENSE),
  included from `vendor/mbedtls/LICENSE` in the app bundle.

## Mozilla CA certificate bundle (curl CA Extract)

- Purpose: trusted root certificates for Tubie's TLS client.
- Source: [Mozilla certificate store converted to PEM by curl](https://curl.se/docs/caextract.html).
- License: [Mozilla Public License 2.0](https://www.mozilla.org/MPL/2.0/).
- Location: `Resources/cacert.pem`, downloaded from
  <https://curl.se/ca/cacert.pem> at build time. The original certificate and
  conversion notices are retained in the file. The full MPL-2.0 text is included
  in the app license directory. The upstream source and dated
  versions of the bundle are available from the CA Extract page.

## System frameworks and libraries

The application links to the iOS system frameworks listed in the Makefile and
the system-provided zlib (`-lz`). These are provided by iOS. The zlib project
uses the [zlib license](https://zlib.net/zlib_license.html).

## libwebp

- Purpose: decode bounded static and animated WebP comment previews on older iOS releases.
- Version: 1.6.0, decoder and demuxer portions.
- Source: [libwebp](https://github.com/webmproject/libwebp/tree/v1.6.0).
- License: [BSD 3-Clause](https://github.com/webmproject/libwebp/blob/v1.6.0/COPYING), copyright Google Inc. and contributors, with the upstream patent grant in `PATENTS`.
  The build distributes `COPYING`, `PATENTS` and `AUTHORS` in the app's license directory.

## Separately installed host tools

- [yt-dlp](https://github.com/yt-dlp/yt-dlp/blob/master/README.md#licensing)
  (Unlicense for its source/PyPI package; other release formats have additional
  notices) is used by the optional `tools/ytresolve.py` resolver.
- [Pillow](https://github.com/python-pillow/Pillow/blob/main/LICENSE) (PIL license,
  identified as HPND in older versions and MIT-CMU in current releases) and
  [librsvg](https://gnome.pages.gitlab.gnome.org/librsvg/) (LGPL-2.1-or-later) are
  used to generate image resources. The asset generator also uses an installed
  font, preferring [DejaVu Sans Bold](https://dejavu-fonts.github.io/License.html)
  on Linux (Bitstream Vera and Arev font licenses; DejaVu changes are public domain).
- [Theos](https://github.com/theos/theos/blob/master/LICENSE.md), the compiler
  toolchain, and the iOS SDK are build prerequisites. Their own licenses apply.

SponsorBlock, Return YouTube Dislike and Google/YouTube are remote services
accessed through Tubie's own HTTP client.
