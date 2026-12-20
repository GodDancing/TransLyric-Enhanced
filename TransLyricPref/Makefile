THEOS ?= $(CURDIR)/../tools/theos
PREFERENCES_FRAMEWORK_DIR ?= $(CURDIR)/../tools/frameworks

TARGET := iphone:clang:16.5:14.0
ARCHS := arm64 arm64e
THEOS_PACKAGE_SCHEME ?= roothide

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = TransLyricEnhancedPref

TransLyricEnhancedPref_FILES = lycRootListController.m TLLogViewController.m TLSourceListController.m TLAppleCredentialsController.m TLQQCredentialsController.m TLCacheSongsController.m TLManualLyricSearchController.m ../Shared/TLConstants.m ../Shared/TLAppleLyricsSession.m ../Shared/TLQQSession.m ../Shared/TLSongCacheManager.m
TransLyricEnhancedPref_FRAMEWORKS = UIKit Foundation QuartzCore
TransLyricEnhancedPref_PRIVATE_FRAMEWORKS = Preferences
TransLyricEnhancedPref_INSTALL_PATH = /Library/PreferenceBundles
TransLyricEnhancedPref_CFLAGS = -fobjc-arc
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
TransLyricEnhancedPref_LDFLAGS = -lroothide -F$(PREFERENCES_FRAMEWORK_DIR)
else
TransLyricEnhancedPref_LDFLAGS = -F$(PREFERENCES_FRAMEWORK_DIR)
endif

include $(THEOS_MAKE_PATH)/bundle.mk
