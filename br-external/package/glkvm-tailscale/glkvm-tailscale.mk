################################################################################
#
# glkvm-tailscale: official static binaries, not built from source here
# (Buildroot 2025.02's own tailscale package is the much older 1.78).
#
################################################################################

GLKVM_TAILSCALE_VERSION = 1.106.4
GLKVM_TAILSCALE_SOURCE = tailscale_$(GLKVM_TAILSCALE_VERSION)_arm64.tgz
GLKVM_TAILSCALE_SITE = https://pkgs.tailscale.com/stable
GLKVM_TAILSCALE_LICENSE = BSD-3-Clause
GLKVM_TAILSCALE_DEPENDENCIES = ca-certificates

define GLKVM_TAILSCALE_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/tailscaled $(TARGET_DIR)/usr/sbin/tailscaled
	$(INSTALL) -D -m 0755 $(@D)/tailscale $(TARGET_DIR)/usr/bin/tailscale
endef

$(eval $(generic-package))
