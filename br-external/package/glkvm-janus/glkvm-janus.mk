################################################################################
#
# glkvm-janus
#
################################################################################

GLKVM_JANUS_VERSION = 1.3.1
GLKVM_JANUS_SITE = $(call github,meetecho,janus-gateway,v$(GLKVM_JANUS_VERSION))
GLKVM_JANUS_LICENSE = GPL-3.0 with OpenSSL exception, BSD-3-Clause (webrtc-adapter)
GLKVM_JANUS_LICENSE_FILES = COPYING
GLKVM_JANUS_INSTALL_STAGING = YES
GLKVM_JANUS_AUTORECONF = YES
GLKVM_JANUS_DEPENDENCIES = host-pkgconf jansson libnice libsrtp libglib2 \
	openssl libconfig libwebsockets

# janus.js imports this; same file the vendor ships (sha256-identical).
GLKVM_JANUS_ADAPTER_VERSION = 9.0.1
GLKVM_JANUS_ADAPTER = webrtc-adapter-$(GLKVM_JANUS_ADAPTER_VERSION).tgz
GLKVM_JANUS_EXTRA_DOWNLOADS = https://registry.npmjs.org/webrtc-adapter/-/$(GLKVM_JANUS_ADAPTER)

GLKVM_JANUS_CONF_OPTS = \
	--disable-docs \
	--disable-data-channels \
	--disable-turn-rest-api \
	--disable-all-plugins \
	--disable-all-transports \
	--disable-all-handlers \
	--disable-all-loggers \
	--disable-all-js-modules \
	--disable-systemd-sockets \
	--enable-websockets

# The kvmd web UI loads janus.js as an ES module (same three edits PiKVM and
# the vendor apply) next to webrtc-adapter.
define GLKVM_JANUS_INSTALL_JS
	rm -rf $(TARGET_DIR)/usr/share/janus $(TARGET_DIR)/usr/share/doc/janus-gateway \
		$(TARGET_DIR)/etc/janus
	mkdir -p $(TARGET_DIR)/usr/share/janus/javascript
	sed -e 's|^var Janus = (function (factory) {|import "./adapter.js";\n\nexport var Janus = (function (factory) {|' \
	    -e 's|iceServers: iceServers,|iceServers: (typeof iceServers === "function" ? iceServers() : iceServers),|' \
		$(@D)/html/demos/janus.js > $(TARGET_DIR)/usr/share/janus/javascript/janus.js
	grep -q '^export var Janus' $(TARGET_DIR)/usr/share/janus/javascript/janus.js
	grep -q 'typeof iceServers === "function"' $(TARGET_DIR)/usr/share/janus/javascript/janus.js
	tar -xzOf $(GLKVM_JANUS_DL_DIR)/$(GLKVM_JANUS_ADAPTER) package/out/adapter.js \
		> $(TARGET_DIR)/usr/share/janus/javascript/adapter.js
endef
GLKVM_JANUS_POST_INSTALL_TARGET_HOOKS += GLKVM_JANUS_INSTALL_JS

$(eval $(autotools-package))
