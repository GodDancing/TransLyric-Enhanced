THEOS ?= $(CURDIR)/tools/theos
PREFERENCES_FRAMEWORK_DIR ?= $(CURDIR)/tools/frameworks
export THEOS
export PREFERENCES_FRAMEWORK_DIR

TARGET := iphone:clang:16.5:14.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = Music
THEOS_PACKAGE_SCHEME ?= roothide
export THEOS_PACKAGE_SCHEME

TARGET_CODESIGN = ldid
TARGET_CODESIGN_FLAGS = -S

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = TransLyricEnhanced

TransLyricEnhanced_FILES = Tweak.xm Shared/TLDiagnostics.m Shared/TLConstants.m Shared/TLLogStore.m Shared/TLTTML.m Shared/TLTranslator.m Shared/TLTranslationEvidence.m Shared/TLLyricsRace.m Shared/TLTTMLBuilder.m Shared/TLQRC.c Shared/TLAlbumResolver.m Shared/TLTrackIdentityResolver.m Shared/TLAppleLyricsSession.m Shared/TLQQSession.m Shared/TLAppleMusicIdentity.m Shared/TLSongCacheManager.m Shared/TLNativeAnimationInspector.swift
TransLyricEnhanced_CFLAGS = -fobjc-arc -I$(SYSROOT)/usr/include/libxml2
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
TransLyricEnhanced_LDFLAGS = -lroothide -lxml2 -lz
else
TransLyricEnhanced_LDFLAGS = -lxml2 -lz
endif
TransLyricEnhanced_FRAMEWORKS = UIKit Foundation MediaPlayer AVFoundation CoreMedia
TransLyricEnhanced_PRIVATE_FRAMEWORKS = MediaPlayer
TransLyricEnhanced_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += TransLyricPref
include $(THEOS_MAKE_PATH)/aggregate.mk
