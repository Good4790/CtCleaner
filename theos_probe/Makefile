THEOS = /home/user/theos
TARGET = iphone:clang:16.5
TARGET_OS_DEPLOYMENT_VERSION = 15.0
ARCHS = arm64
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CtProbe
CtProbe_FILES = Probe.xm

include $(THEOS)/makefiles/tweak.mk
