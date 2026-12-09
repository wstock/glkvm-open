################################################################################
#
# ustreamer-mpp
#
################################################################################

# master after v6.67: the commit the patch is made against.
USTREAMER_MPP_VERSION = 922590b3bd40f5db9e60389f257a78c6ebaddfe8
USTREAMER_MPP_SITE = $(call github,pikvm,ustreamer,$(USTREAMER_MPP_VERSION))
USTREAMER_MPP_LICENSE = GPL-3.0+
USTREAMER_MPP_LICENSE_FILES = LICENSE
USTREAMER_MPP_DEPENDENCIES = host-pkgconf rockchip-mpp-open \
	glkvm-janus jpeg-turbo libevent libbsd jansson opus alsa-lib speexdsp libglib2

# The open MPP library lives in /usr/lib/mpp-open (see rockchip-mpp-open):
# the streamer finds it there by its run path, never the vendor's copy.
USTREAMER_MPP_MAKE_OPTS = \
	CC="$(TARGET_CC)" \
	PKG_CONFIG="$(PKG_CONFIG_HOST_BINARY)" \
	CFLAGS="$(TARGET_CFLAGS)" \
	LDFLAGS="$(TARGET_LDFLAGS) -Wl,-rpath,/usr/lib/mpp-open" \
	WITH_PYTHON=0 WITH_JANUS=0 WITH_V4P=0 WITH_GPIO=0 WITH_SYSTEMD=0 \
	WITH_PTHREAD_NP=1 WITH_SETPROCTITLE=1 WITH_PDEATHSIG=1 \
	MK_WITH_MPP=1

define USTREAMER_MPP_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D) apps $(USTREAMER_MPP_MAKE_OPTS)
	$(TARGET_MAKE_ENV) $(MAKE) -C $(@D)/janus \
		CC="$(TARGET_CC)" PKG_CONFIG="$(PKG_CONFIG_HOST_BINARY)" \
		MK_WITH_PTHREAD_NP=1 \
		CFLAGS="$(TARGET_CFLAGS) -I$(STAGING_DIR)/usr/include/janus `$(PKG_CONFIG_HOST_BINARY) --cflags glib-2.0`" \
		LDFLAGS="$(TARGET_LDFLAGS) `$(PKG_CONFIG_HOST_BINARY) --libs glib-2.0`"
endef

define USTREAMER_MPP_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/src/ustreamer.bin $(TARGET_DIR)/usr/bin/ustreamer-mpp
	$(INSTALL) -D -m 0755 $(@D)/src/ustreamer-dump.bin $(TARGET_DIR)/usr/bin/ustreamer-mpp-dump
	$(INSTALL) -D -m 0755 $(@D)/janus/libjanus_ustreamer.so \
		$(TARGET_DIR)/usr/lib/ustreamer/janus-mpp/libjanus_ustreamer.so
endef

$(eval $(generic-package))
