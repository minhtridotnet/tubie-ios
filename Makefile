# Tubie - YouTube client for jailbroken iOS with its own TLS stack. One source tree, two packages (Theos):
#   make package                               armv7 (5.0) and arm64 (7.0) for iOS 5-14, SDK 9.3
#   make package THEOS_PACKAGE_SCHEME=rootless arm64 for iOS 14-17 (the iOS 16.5 SDK, deployment target 14.0):
#                                              the .deb for rootless jailbreaks, the IPA for TrollStore
# (`make clean` between the two; CI builds both, see .github/workflows/build.yml)

ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
TARGET := iphone:clang:16.5:14.0
ARCHS := arm64
else
TARGET := iphone:clang:9.3
TARGET_OS_DEPLOYMENT_VERSION := 5.0
TARGET_OS_DEPLOYMENT_VERSION_arm64 := 7.0
ARCHS := armv7 arm64
endif
DEBUG ?= 0

# Device used by `make install` (Theos) - overridden by tools/ipad.ps1 anyway
# Set THEOS_DEVICE_IP explicitly when installing to your own device.
THEOS_DEVICE_USER ?= root

include $(THEOS)/makefiles/common.mk

ifneq ($(THEOS_PACKAGE_SCHEME),rootless)
# The legacy cross-toolchain lacks the arm64 128-bit division helper.
# Use Mbed TLS's portable limb division for this slice only.
arm64_CFLAGS += -DMBEDTLS_NO_UDBL_DIVISION

# NSObject moved between CoreFoundation and libobjc. Let dyld resolve only
# these two symbols by name, leaving the other imports tied to their libraries.
IOS5_LINK_DIR := $(THEOS_PROJECT_DIR)/.theos/ios5-link
armv7_LDFLAGS += -L"$(IOS5_LINK_DIR)" -Wl,-U,'_OBJC_CLASS_$$_NSObject' -Wl,-U,'_OBJC_METACLASS_$$_NSObject'

before-all::
	mkdir -p "$(IOS5_LINK_DIR)"
	sed 's/_NSObject, //g; s/_NSObject\.isa, //g' "$(THEOS_SDKS_PATH)/iPhoneOS9.3.sdk/usr/lib/libobjc.A.tbd" > "$(IOS5_LINK_DIR)/libobjc.A.tbd"
	ln -sf libobjc.A.tbd "$(IOS5_LINK_DIR)/libobjc.tbd"
endif

before-all::
	python3 "$(THEOS_PROJECT_DIR)/tools/generate_licenses.py"
	python3 "$(THEOS_PROJECT_DIR)/tools/generate_revision.py"

APPLICATION_NAME := Tubie

Tubie_FILES := $(wildcard vendor/PSTCollectionView/*.m)  $(wildcard src/*.m) $(wildcard src/*/*.m) \
                  vendor/mbedtls_glue.c \
                  $(wildcard vendor/mbedtls/library/*.c)

# libwebp's decoder/demuxer and ARM DSP sources only (no encoders or command-line tools).
WEBP_SRC := vendor/libwebp/src
WEBP_DSP := alpha_processing cpu dec dec_clip_tables filters lossless rescaler upsampling yuv \
            alpha_processing_neon dec_neon filters_neon lossless_neon rescaler_neon upsampling_neon yuv_neon
WEBP_UTILS := bit_reader_utils color_cache_utils filters_utils huffman_utils palette quant_levels_dec_utils \
              rescaler_utils random_utils thread_utils utils
Tubie_FILES += src/Net/TBWebPPreview.c $(wildcard $(WEBP_SRC)/dec/*.c) $(wildcard $(WEBP_SRC)/demux/*.c) \
               $(addprefix $(WEBP_SRC)/dsp/,$(addsuffix .c,$(WEBP_DSP))) \
               $(addprefix $(WEBP_SRC)/utils/,$(addsuffix .c,$(WEBP_UTILS)))

Tubie_FRAMEWORKS := UIKit Foundation CoreGraphics QuartzCore CoreText Security ImageIO AVFoundation CoreMedia CoreVideo MediaPlayer AudioToolbox

# Flags for every C-family file (also the vendored mbedTLS sources)
Tubie_CFLAGS := -Ivendor/PSTCollectionView  -Isrc -Isrc/Net -Isrc/YouTube -Isrc/UI -Isrc/Util \
                   -Ivendor -Ivendor/mbedtls/include -Ivendor/mbedtls/library -Ivendor/libwebp -Ivendor/libwebp/src \
                   -Os -fvisibility=hidden \
                   -Wall -Wno-unused-variable -Wno-unused-function -Wno-unused-but-set-variable \
                   -Wno-deprecated-declarations -Wno-unknown-warning-option \
                   -Wno-nullability-completeness -Wno-nullability-completeness-on-arrays -Wno-error

# Optional legacy input for a private build: fills a missing saved secret for a custom OAuth client ID.
# The public CI build leaves it empty; Settings -> Account supports entering the ID and secret on the device.
# Private built-in TV flow defaults are configured in Config/TBServiceConfig.h instead.
TUBIE_GOOGLE_CLIENT_SECRET ?=
Tubie_CFLAGS += -DTB_GOOGLE_CLIENT_SECRET=\"$(strip $(TUBIE_GOOGLE_CLIENT_SECRET))\"

# Objective-C only: ARC; APIs newer than the deployment target are warnings here and turned into errors for our
# own sources by the pragma in src/TBCommon.h (vendored code only warns). src/Util/TBModern.m bridges the newer
# iOS on its own terms and opts out.
Tubie_OBJCFLAGS := -include src/Util/TBFoundationCompatibility.h -fobjc-arc -Wunguarded-availability

Tubie_LDFLAGS := -lz

include $(THEOS)/makefiles/application.mk

TUBIE_STAGED_APP := $(THEOS_STAGING_DIR)/Applications/Tubie.app
TUBIE_STAGED_BIN := $(TUBIE_STAGED_APP)/Tubie

ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
# The arm64 bundle: iOS 14.0+, arm64 required, a launch screen the system draws instead of the iOS 6 launch
# images (tools/modern_bundle.py), signed again with the entitlements afterwards.
after-stage::
	python3 "$(THEOS_PROJECT_DIR)/tools/modern_bundle.py" "$(TUBIE_STAGED_APP)"
	ldid -S"$(THEOS_PROJECT_DIR)/entitlements-arm64.xml" "$(TUBIE_STAGED_BIN)"
# The .deb is for rootless jailbreaks (iOS 15 and newer; Theos sets Architecture: iphoneos-arm64 and the /var/jb
# prefix itself) and tells the home screen about the app when installed or removed. The control file's Depends line
# (iOS 5.0 up to 14.x for the classic package) is replaced whole.
before-package::
	sed -i -e 's/^Depends: .*/Depends: firmware (>= 15.0)/' "$(THEOS_STAGING_DIR)/DEBIAN/control"
	printf '%s\n' '#!/bin/sh' '[ "$$1" = configure ] || exit 0' \
		'command -v uicache >/dev/null 2>&1 && { uicache -p /var/jb/Applications/Tubie.app >/dev/null 2>&1 || uicache -a >/dev/null 2>&1; }' \
		'exit 0' > "$(THEOS_STAGING_DIR)/DEBIAN/postinst"
	printf '%s\n' '#!/bin/sh' '[ "$$1" = remove ] || exit 0' \
		'command -v uicache >/dev/null 2>&1 && uicache -a >/dev/null 2>&1' \
		'exit 0' > "$(THEOS_STAGING_DIR)/DEBIAN/postrm"
	chmod 0755 "$(THEOS_STAGING_DIR)/DEBIAN/postinst" "$(THEOS_STAGING_DIR)/DEBIAN/postrm"
else
# The iOS 9.3 SDK places the NSURL* loading classes in CFNetwork; on iOS 6 they live in Foundation and dyld aborts at
# launch when the binary asks CFNetwork for them. The app avoids those classes, but should the linker still record
# CFNetwork, the load command is pointed at Foundation (harmless when there is none), then the binary is signed again.
after-stage::
	install_name_tool -change /System/Library/Frameworks/CFNetwork.framework/CFNetwork /System/Library/Frameworks/Foundation.framework/Foundation "$(TUBIE_STAGED_BIN)" || true
	ldid -S"$(THEOS_PROJECT_DIR)/entitlements.xml" "$(TUBIE_STAGED_BIN)"
endif
