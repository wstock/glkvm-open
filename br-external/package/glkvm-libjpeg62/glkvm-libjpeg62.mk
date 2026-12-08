################################################################################
#
# glkvm-libjpeg62: libjpeg.so.62 for the vendor ustreamer (runtime only)
#
################################################################################

GLKVM_LIBJPEG62_VERSION = 2.1.5
GLKVM_LIBJPEG62_SOURCE = libjpeg-turbo-$(GLKVM_LIBJPEG62_VERSION).tar.gz
GLKVM_LIBJPEG62_SITE = https://downloads.sourceforge.net/project/libjpeg-turbo/$(GLKVM_LIBJPEG62_VERSION)
GLKVM_LIBJPEG62_LICENSE = IJG (libjpeg), BSD-3-Clause (TurboJPEG), Zlib (SIMD)
GLKVM_LIBJPEG62_LICENSE_FILES = LICENSE.md README.ijg
GLKVM_LIBJPEG62_CONF_OPTS = -DWITH_JPEG8=OFF -DWITH_JPEG7=OFF -DWITH_TURBOJPEG=OFF \
	-DENABLE_STATIC=OFF -DENABLE_SHARED=ON -DWITH_SIMD=ON -DCMAKE_POSITION_INDEPENDENT_CODE=ON

# Only the versioned runtime library: no headers, no libjpeg.so link, so
# nothing built here can pick the v6b ABI by accident.
define GLKVM_LIBJPEG62_INSTALL_TARGET_CMDS
	cp -a $(@D)/libjpeg.so.62* $(TARGET_DIR)/usr/lib/
endef

$(eval $(cmake-package))
