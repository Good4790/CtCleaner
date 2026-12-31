THEOS = /home/user/theos
TARGET = iphone:clang:16.5
TARGET_OS_DEPLOYMENT_VERSION = 15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CtCleaner
CtCleaner_FILES = CtCleaner.m
CtCleaner_CFLAGS = -Wno-deprecated-declarations -Wno-unused-function -Wno-unneeded-internal-declaration -Wno-unused-variable

include $(THEOS)/makefiles/tweak.mk
