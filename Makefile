PYTHON ?= python3
JOBS ?= 8
export PYTHON JOBS
windows_shell := $(filter MSYS% MINGW% UCRT%,$(shell uname -s))
BUILD_COMMON_PYTHON := $(abspath build-common/python)
ifneq ($(windows_shell),)
BUILD_COMMON_PYTHON := $(shell cygpath -am "$(BUILD_COMMON_PYTHON)")
export PYTHONPATH := $(BUILD_COMMON_PYTHON)$(if $(PYTHONPATH),;$(PYTHONPATH))
else
export PYTHONPATH := $(BUILD_COMMON_PYTHON)$(if $(PYTHONPATH),:$(PYTHONPATH))
endif
export PYTHONDONTWRITEBYTECODE := 1

graphics_components := graphics-angle graphics-swiftshader-gles graphics-swiftshader-vulkan graphics-vulkan
ifneq ($(shell uname -s),Darwin)
graphics_components += graphics-mesa
endif
ifneq ($(windows_shell),)
host_components := windows-host-libraries
endif

.PHONY: check build qt netsim graphics $(graphics_components) $(host_components) firmware package verify package-name

check: check-scripts
	shellcheck ci/*.sh
	shellcheck -s sh tests/init

build: qt netsim graphics $(host_components) firmware
	$(MAKE) package

graphics: $(graphics_components)

ifneq ($(host_components),)
graphics-mesa: graphics-vulkan
endif

qt netsim $(graphics_components) $(host_components) firmware package:
	bash scripts/component.sh $@

verify:
	$(PYTHON) scripts/verify.py

package-name:
	@$(PYTHON) scripts/package.py --name

check-scripts: export MYPYPATH := $(BUILD_COMMON_PYTHON)$(if $(MYPYPATH),:$(MYPYPATH))
include build-common/mk/check.mk
