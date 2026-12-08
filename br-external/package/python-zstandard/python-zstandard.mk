PYTHON_ZSTANDARD_VERSION = 0.22.0
PYTHON_ZSTANDARD_SOURCE = zstandard-$(PYTHON_ZSTANDARD_VERSION).tar.gz
PYTHON_ZSTANDARD_SITE = https://files.pythonhosted.org/packages/5d/91/2162ab4239b3bd6743e8e407bc2442fca0d326e2d77b3f4a88d90ad5a1fa
PYTHON_ZSTANDARD_SETUP_TYPE = setuptools
PYTHON_ZSTANDARD_LICENSE = BSD-3-Clause
PYTHON_ZSTANDARD_LICENSE_FILES = LICENSE

# C backend only (no cffi on the target), and build with the host's
# setuptools instead of the exact versions upstream pins in pyproject.toml.
define PYTHON_ZSTANDARD_NO_CFFI
	$(SED) 's/^CFFI_BACKEND = True/CFFI_BACKEND = False/' $(@D)/setup.py
	$(SED) '/"cffi==/d; s/"setuptools==[^"]*"/"setuptools"/; s/"wheel==[^"]*"/"wheel"/' \
		$(@D)/pyproject.toml
endef
PYTHON_ZSTANDARD_POST_PATCH_HOOKS += PYTHON_ZSTANDARD_NO_CFFI

$(eval $(python-package))
