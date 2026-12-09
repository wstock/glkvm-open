################################################################################
#
# rockchip-mpp-open
#
################################################################################

# develop branch, 2026-11-03 (after release 1.1.0): RV1126B support is in
# osal/mpp_soc.c. The revision Rackside-RM10 measured 4K30 with.
ROCKCHIP_MPP_OPEN_VERSION = 9b56348cc61393c84662e6d6dd78feae67773a36
ROCKCHIP_MPP_OPEN_SITE = $(call github,rockchip-linux,mpp,$(ROCKCHIP_MPP_OPEN_VERSION))
ROCKCHIP_MPP_OPEN_LICENSE = Apache-2.0, MIT
ROCKCHIP_MPP_OPEN_LICENSE_FILES = LICENSES/Apache-2.0 LICENSES/MIT
ROCKCHIP_MPP_OPEN_INSTALL_STAGING = YES
ROCKCHIP_MPP_OPEN_CONF_OPTS = -DBUILD_TEST=OFF -DWARNINGS_AS_ERRORS=OFF

# Only the library, and beside the vendor's copy, not over it.
define ROCKCHIP_MPP_OPEN_INSTALL_TARGET_CMDS
	rm -rf $(TARGET_DIR)/usr/lib/mpp-open
	$(INSTALL) -D -m 0755 $(STAGING_DIR)/usr/lib/librockchip_mpp.so.0 \
		$(TARGET_DIR)/usr/lib/mpp-open/librockchip_mpp.so.0
	ln -s librockchip_mpp.so.0 $(TARGET_DIR)/usr/lib/mpp-open/librockchip_mpp.so.1
endef

$(eval $(cmake-package))
