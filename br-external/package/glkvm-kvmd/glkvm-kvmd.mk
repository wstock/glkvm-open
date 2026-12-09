################################################################################
#
# glkvm-kvmd
#
################################################################################

GLKVM_KVMD_VERSION = 3e8dd23c4bd638a4650433664cc3b0f3b4d29395
GLKVM_KVMD_SITE = $(call github,gl-inet,glkvm,$(GLKVM_KVMD_VERSION))
GLKVM_KVMD_LICENSE = GPL-3.0+
GLKVM_KVMD_LICENSE_FILES = LICENSE
GLKVM_KVMD_DEPENDENCIES = python3 ustreamer-open \
	python-aiohttp python-aiofiles python-async-lru python-chardet \
	python-dbus-next python-evdev python-gpiod python-netifaces \
	python-passlib python-pillow python-psutil python-pygments \
	python-pyotp python-pyyaml python-qrcode python-serial \
	python-serial-asyncio python-setproctitle python-six python-xlib \
	python-zstandard

GLKVM_KVMD_SITE_PACKAGES = $(TARGET_DIR)/usr/lib/python$(PYTHON3_VERSION_MAJOR)/site-packages

# Apps we do not ship, and the API modules whose registration patch 0001
# removes. Deleting them makes any leftover import an immediate error.
GLKVM_KVMD_DROP = \
	apps/ipmi apps/vnc apps/oled \
	apps/kvmd/api/repeater.py apps/kvmd/api/astrowarp.py apps/kvmd/api/netbird.py \
	apps/kvmd/api/netbird_daemon.py apps/kvmd/api/cloudflare.py \
	apps/kvmd/api/zerotier.py apps/kvmd/api/tailscale.py \
	apps/kvmd/api/upgrade.py

# name=module, installed as /usr/bin/<name>
GLKVM_KVMD_SCRIPTS = \
	kvmd=kvmd.apps.kvmd \
	kvmd-otg=kvmd.apps.otg \
	kvmd-otgconf=kvmd.apps.otgconf \
	kvmd-otgmsd=kvmd.apps.otgmsd \
	kvmd-htpasswd=kvmd.apps.htpasswd \
	kvmd-totp=kvmd.apps.totp \
	kvmd-janus=kvmd.apps.janus \
	kvmd-helper-otgmsd-remount=kvmd.helpers.remount

# Board facts (model, USB ids, MAC) come from /run/glkvm/hw-info, written by
# our glkvm-hwinfo, and not from the vendor's closed gl-hw-info.ko: the open
# kernel has no such module, and on the vendor kernel /proc/gl-hw-info also
# holds the unit's serial, cloud tokens and certificate.
define GLKVM_KVMD_OWN_HWINFO
	grep -rl --include='*.py' '/proc/gl-hw-info' $(@D)/kvmd | \
		xargs sed -i 's|/proc/gl-hw-info|/run/glkvm/hw-info|g'
	! grep -rq --include='*.py' '/proc/gl-hw-info' $(@D)/kvmd
endef
GLKVM_KVMD_POST_PATCH_HOOKS += GLKVM_KVMD_OWN_HWINFO

define GLKVM_KVMD_INSTALL_TARGET_CMDS
	rm -rf $(GLKVM_KVMD_SITE_PACKAGES)/kvmd
	mkdir -p $(GLKVM_KVMD_SITE_PACKAGES)
	cp -r $(@D)/kvmd $(GLKVM_KVMD_SITE_PACKAGES)/kvmd
	$(foreach d,$(GLKVM_KVMD_DROP),rm -rf $(GLKVM_KVMD_SITE_PACKAGES)/kvmd/$(d)$(sep))
	find $(GLKVM_KVMD_SITE_PACKAGES)/kvmd -name '*.mako' -delete
	$(foreach s,$(GLKVM_KVMD_SCRIPTS),\
		printf '#!/usr/bin/python3\nimport sys\nfrom %s import main\nif __name__ == "__main__":\n    sys.exit(main())\n' \
			$(word 2,$(subst =, ,$(s))) > $(TARGET_DIR)/usr/bin/$(word 1,$(subst =, ,$(s)))$(sep)\
		chmod 0755 $(TARGET_DIR)/usr/bin/$(word 1,$(subst =, ,$(s)))$(sep))
	rm -rf $(TARGET_DIR)/usr/share/kvmd
	mkdir -p $(TARGET_DIR)/usr/share/kvmd/extras
	cp -r $(@D)/web $(TARGET_DIR)/usr/share/kvmd/web
	rm -rf $(TARGET_DIR)/usr/share/kvmd/web/ipmi $(TARGET_DIR)/usr/share/kvmd/web/vnc
	find $(TARGET_DIR)/usr/share/kvmd/web -name '*.pug' -delete
	cp -r $(@D)/extras/janus $(TARGET_DIR)/usr/share/kvmd/extras/janus
	cp -r $(@D)/contrib/keymaps $(TARGET_DIR)/usr/share/kvmd/keymaps
	mkdir -p $(TARGET_DIR)/etc/kvmd/nginx
	$(foreach f,kvmd.ctx-http.conf kvmd.ctx-server.conf loc-bigpost.conf \
		loc-login.conf loc-nobuffering.conf loc-nocache.conf loc-proxy.conf \
		loc-websocket.conf mime-types.conf,\
		$(INSTALL) -m 0644 $(@D)/configs/nginx/$(f) $(TARGET_DIR)/etc/kvmd/nginx/$(f)$(sep))
endef

$(eval $(generic-package))
