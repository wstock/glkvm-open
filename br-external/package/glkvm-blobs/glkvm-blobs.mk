################################################################################
#
# glkvm-blobs: the only vendor files in the image. See docs/BLOBS.md.
#
################################################################################

GLKVM_BLOBS_VERSION = 1.10.3
GLKVM_BLOBS_SOURCE = glkvm-RM10-1.10.3-1122-1795347044.img
GLKVM_BLOBS_SITE = https://fw.gl-inet.com/kvm/rm10/release
GLKVM_BLOBS_LICENSE = Proprietary (GL.iNet / Rockchip), not redistributable
GLKVM_BLOBS_REDISTRIBUTE = NO
GLKVM_BLOBS_DEPENDENCIES = host-squashfs host-python3 \
	libdrm alsa-lib glkvm-libjpeg62 libevent libbsd jansson opus speexdsp libglib2

GLKVM_BLOBS_SETS = core \
	$(if $(BR2_PACKAGE_GLKVM_BLOBS_MEDIA),media) \
	$(if $(BR2_PACKAGE_GLKVM_BLOBS_WIFI),wifi)

ifeq ($(BR2_PACKAGE_GLKVM_BLOBS_MEDIA),y)
GLKVM_BLOBS_DEPENDENCIES += libwebsockets cjson
endif

# The "archive" is a Rockchip RKFW update image, not a tarball: pull the
# squashfs rootfs partition out of it, then only the manifest's paths.
define GLKVM_BLOBS_EXTRACT_CMDS
	$(HOST_DIR)/bin/python3 $(GLKVM_BLOBS_PKGDIR)/rkfw-extract.py \
		$(GLKVM_BLOBS_DL_DIR)/$(GLKVM_BLOBS_SOURCE) rootfs $(@D)/rootfs.img
	$(GLKVM_BLOBS_PKGDIR)/blobs.sh extract $(GLKVM_BLOBS_PKGDIR)/blobs.manifest \
		$(@D)/rootfs.img $(@D)/x $(HOST_DIR)/bin/unsquashfs $(GLKVM_BLOBS_SETS)
	rm -f $(@D)/rootfs.img
endef

define GLKVM_BLOBS_INSTALL_TARGET_CMDS
	$(GLKVM_BLOBS_PKGDIR)/blobs.sh install $(GLKVM_BLOBS_PKGDIR)/blobs.manifest \
		$(@D)/x $(TARGET_DIR) $(GLKVM_BLOBS_SETS)
	ln -sf librockchip_mpp.so.0 $(TARGET_DIR)/usr/lib/librockchip_mpp.so.1
	ln -sf librga.so.2.1.0 $(TARGET_DIR)/usr/lib/librga.so.2
	ln -sf librga.so.2 $(TARGET_DIR)/usr/lib/librga.so
endef

$(eval $(generic-package))
