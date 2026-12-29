include Config/Constants.xcconfig
-include Config/local.xcconfig

CONFIG ?= Debug
CODE_SIGN_IDENTITY ?= Apple Development
CODE_SIGN_STYLE ?= Automatic
SWIFT_MK_REQUIRED_SETTINGS := DEVELOPMENT_TEAM

export AGENT_MACH_SERVICE_NAME AGENT_LAUNCH_AGENT_PLIST_NAME AGENT_EXECUTABLE_NAME AGENT_APP_BUNDLE_NAME
export AGENT_BUNDLE_ID PROVIDER_BUNDLE_ID APP_GROUP_ID
export MARKETING_VERSION ?= 0.0.0
export CURRENT_PROJECT_VERSION ?= 0
export RELEASE_TAG ?=
export TUIST_MARKETING_VERSION := $(MARKETING_VERSION)
export TUIST_CURRENT_PROJECT_VERSION := $(CURRENT_PROJECT_VERSION)

# Render the constants before SwiftPM compiles CellTunnelCore for the developer tool.
CELL_TUNNEL_DEV = "$(SWIFT_MK_BIN)" toolchain run-tool --package-path Tools --product CellTunnelDev --
RENDER_CONFIG := swift Tools/RenderConfig/main.swift
SWIFT_GENERATE_CMD = $(RENDER_CONFIG) && $(CELL_TUNNEL_DEV) generate
SWIFT_MK_GENERATE_OUTPUTS := Sources/CellTunnelCore/Generated/Config.generated.swift Generated/CellTunnelAgent/agent-launchd.plist
SWIFT_MK_DERIVED_DATA := $(CURDIR)/build/DerivedData
SWIFT_XCODE_WORKSPACE := CellTunnel.xcworkspace
SWIFT_XCODE_GENERATOR := tuist
SWIFT_XCODE_COVERAGE_CONFIGURATION := $(CONFIG)
SWIFT_XCODE_PREBUILD_CMD = $(CELL_TUNNEL_DEV) prebuild

SWIFT_BUILD_CMD = $(CELL_TUNNEL_DEV) compile all $(CONFIG)
SWIFT_TEST_CMD = $(CELL_TUNNEL_DEV) test
SWIFT_CLEAN_CMD = $(RENDER_CONFIG) && $(CELL_TUNNEL_DEV) clean
SWIFT_ANALYZE_CMD = $(CELL_TUNNEL_DEV) analyze
SWIFT_RUN_CMD = printf 'Use make run-catalyst, run-iphone or run-iphone-sim.\n' >&2 && exit 1
SWIFT_DEPLOY_CMD = printf 'Use make iphone-install or install-mac.\n' >&2 && exit 1
SWIFT_MK_BUILD_VARIANT := $(CONFIG)
SWIFT_MK_BUILD_SETTINGS := $(MARKETING_VERSION) $(CURRENT_PROJECT_VERSION) $(RELEASE_TAG) $(CODE_SIGN_STYLE)
SWIFT_MK_BUILD_INPUTS := $(wildcard Templates/*/*.template Apps/*/Entitlements/*.entitlements patches/manifest.json patches/*/*.patch)
SWIFT_MK_BUILD_PRODUCTS := Products/celltunnelctl Products/$(CONFIG)/$(AGENT_APP_BUNDLE_NAME)
SWIFT_MK_BUILD_PRODUCTS += $(foreach sdk,iphoneos iphonesimulator maccatalyst,Products/$(CONFIG)-$(sdk)/CellTunnelPhone.app)

SWIFT_MK_RELEASE_BUILD_CMD = $(CELL_TUNNEL_DEV) compile mac Release && $(CELL_TUNNEL_DEV) compile mac-catalyst Release && $(CELL_TUNNEL_DEV) package Release

SWIFT_MK_BASE_URL := https://raw.githubusercontent.com/agoodkind/swift-makefile/agoodkind/engine-in-binary
SWIFT_MK_RELEASE_TAG := 26.12.29-pre.202612290005+4612d52
include bootstrap.mk

.DEFAULT_GOAL := check

# Verify signs all platforms for the App Store. Only the release uses Developer ID.
build verify verify-build: export SWIFT_MK_VERIFY_SIGNING_ROOTS := Products
ifeq ($(TUIST_DISTRIBUTION_SIGNING),1)
verify verify-build: export SWIFT_MK_SIGN_IDENTITY := Apple Distribution
verify verify-build: export CODE_SIGN_STYLE := Manual
endif
release-build: export TUIST_DEVELOPER_ID_SIGNING := 1
release-build: export CODE_SIGN_STYLE := Manual
ifeq ($(CI_PROVISION_RELEASE),1)
release-build: ci-provision
endif

.PHONY: cell-tunnel-help iphone-install install-mac smoke logs ci-provision
.PHONY: build-all build-mac build-catalyst build-iphone build-iphone-sim build-daemon
.PHONY: run-catalyst run-iphone run-iphone-sim relay-up relay-reload relay-status relay-down mac-logs iphone-logs

ci-provision:
	@"$(SWIFT_MK_BIN)" required-settings ci-provision
	@bundle install
	@bundle exec fastlane ios ci_provision

help: cell-tunnel-help
cell-tunnel-help:
	@printf '\n%s\n' 'Cell Tunnel:'
	@printf '  %-40s %s\n' 'build-all' 'build every platform (same as make build)'
	@printf '  %-40s %s\n' 'build-mac' 'build the Mac agent'
	@printf '  %-40s %s\n' 'build-catalyst' 'build the Mac Catalyst app'
	@printf '  %-40s %s\n' 'build-iphone' 'build the iPhone app for a device'
	@printf '  %-40s %s\n' 'build-iphone-sim' 'build the iPhone app for the simulator'
	@printf '  %-40s %s\n' 'build-daemon' 'build the Mac agent daemon only'
	@printf '  %-40s %s\n' 'run-catalyst' 'build, install, and launch the Mac Catalyst app'
	@printf '  %-40s %s\n' 'run-iphone' 'build, install, and launch the iPhone app on a device'
	@printf '  %-40s %s\n' 'run-iphone-sim' 'build, install, and launch the iPhone app in the simulator'
	@printf '  %-40s %s\n' 'install-mac' 'install the Mac agent into /Applications/CellTunnel'
	@printf '  %-40s %s\n' 'iphone-install' 'install and launch the iPhone app'
	@printf '  %-40s %s\n' 'relay-up WG_CONFIG=<path>' 'bring the relay tunnel up end to end'
	@printf '  %-40s %s\n' 'relay-reload WG_CONFIG=<path>' 'reload the running tunnel config in place'
	@printf '  %-40s %s\n' 'relay-status' 'print tunnel status with a drift verdict'
	@printf '  %-40s %s\n' 'relay-down' 'stop the relay tunnel'
	@printf '  %-40s %s\n' 'mac-logs' 'show or stream Mac agent and tunnel-provider logs'
	@printf '  %-40s %s\n' 'iphone-logs' 'show the iPhone unified log for the project subsystem'
	@printf '  %-40s %s\n' 'smoke WG_CONFIG=<path> PEER=<n>' 'run agent smoke plus connectivity probes'
	@printf '  %-40s %s\n' 'logs' 'stream Mac and iPhone celltunnel logs together'

build-all: build

build-mac: PLATFORM := mac
build-catalyst: PLATFORM := mac-catalyst
build-iphone: PLATFORM := iphone-device
build-iphone-sim: PLATFORM := iphone-simulator
build-daemon: PLATFORM := daemon
build-mac build-catalyst build-iphone build-iphone-sim build-daemon:
	@"$(SWIFT_MK_BIN)" build --command '$(CELL_TUNNEL_DEV) compile $(PLATFORM) $(CONFIG)'

run-catalyst: generate
	@$(CELL_TUNNEL_DEV) activate mac-catalyst $(CONFIG)

run-iphone: generate
	@$(CELL_TUNNEL_DEV) activate iphone $(CONFIG)

run-iphone-sim: generate
	@$(CELL_TUNNEL_DEV) activate iphone-simulator $(CONFIG)

iphone-install: generate
	@$(CELL_TUNNEL_DEV) activate iphone $(CONFIG)

install-mac: build-mac
	@$(CELL_TUNNEL_DEV) install-mac --config $(CONFIG)

relay-up: generate
	@$(CELL_TUNNEL_DEV) relay-up --config "$(WG_CONFIG)"

relay-reload: generate
	@$(CELL_TUNNEL_DEV) relay-reload --config "$(WG_CONFIG)"

relay-status: generate
	@$(CELL_TUNNEL_DEV) relay-status

relay-down: generate
	@$(CELL_TUNNEL_DEV) relay-down

mac-logs: generate
	@$(CELL_TUNNEL_DEV) mac-logs

iphone-logs: generate
	@$(CELL_TUNNEL_DEV) iphone-logs

smoke:
	@test -n "$(WG_CONFIG)" || (printf 'smoke: set WG_CONFIG=<wireguard.conf>\n'; exit 1)
	@test -n "$(PEER)" || (printf 'smoke: set PEER=<1-based peer index>\n'; exit 1)
	@$(MAKE) build-daemon
	@"$(CURDIR)/Products/celltunnelctl" smoke --config "$(WG_CONFIG)" --peer "$(PEER)"

logs: generate
	@$(CELL_TUNNEL_DEV) logs
