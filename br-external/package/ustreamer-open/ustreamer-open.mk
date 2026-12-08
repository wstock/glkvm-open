################################################################################
#
# ustreamer-open
#
################################################################################

USTREAMER_OPEN_VERSION = 6.61
USTREAMER_OPEN_SITE = $(call github,pikvm,ustreamer,v$(USTREAMER_OPEN_VERSION))
USTREAMER_OPEN_LICENSE = GPL-3.0+
USTREAMER_OPEN_LICENSE_FILES = LICENSE
USTREAMER_OPEN_DEPENDENCIES = host-pkgconf python3 host-python-setuptools \
	glkvm-janus jpeg-turbo libevent libbsd jansson opus alsa-lib speexdsp libglib2

USTREAMER_OPEN_MAKE_OPTS = \
	CC="$(TARGET_CC)" \
	PKG_CONFIG="$(PKG_CONFIG_HOST_BINARY)" \
	CFLAGS="$(TARGET_CFLAGS)" \
	LDFLAGS="$(TARGET_LDFLAGS)" \
	WITH_PYTHON=0 WITH_JANUS=0 WITH_V4P=0 WITH_GPIO=0 WITH_SYSTEMD=0 \
	WITH_PTHREAD_NP=1 WITH_SETPROCTITLE=1 WITH_PDEATHSIG=1

define USTREAMER_OPEN_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D) apps $(USTREAMER_OPEN_MAKE_OPTS)
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D)/janus $(USTREAMER_OPEN_MAKE_OPTS) \
		MK_WITH_PTHREAD_NP=1 \
		CFLAGS="$(TARGET_CFLAGS) -I$(STAGING_DIR)/usr/include/janus `$(PKG_CONFIG_HOST_BINARY) --cflags glib-2.0`" \
		LDFLAGS="$(TARGET_LDFLAGS) `$(PKG_CONFIG_HOST_BINARY) --libs glib-2.0`"
	cd $(@D)/python && $(PKG_PYTHON_SETUPTOOLS_ENV) MK_WITH_PTHREAD_NP=1 \
		$(HOST_DIR)/bin/python3 setup.py build
endef

define USTREAMER_OPEN_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/src/ustreamer.bin $(TARGET_DIR)/usr/bin/ustreamer-open
	$(INSTALL) -D -m 0755 $(@D)/src/ustreamer-dump.bin $(TARGET_DIR)/usr/bin/ustreamer-dump
	$(INSTALL) -D -m 0755 $(@D)/janus/libjanus_ustreamer.so \
		$(TARGET_DIR)/usr/lib/ustreamer/janus-open/libjanus_ustreamer.so
	cd $(@D)/python && $(PKG_PYTHON_SETUPTOOLS_ENV) MK_WITH_PTHREAD_NP=1 \
		$(HOST_DIR)/bin/python3 setup.py install --no-compile \
		$(PKG_PYTHON_SETUPTOOLS_INSTALL_OPTS) --root=$(TARGET_DIR)
endef

$(eval $(generic-package))
