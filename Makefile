# 本地与 CI 共用同一入口。构建目录独立于用户可能正在运行的 build/，
# 检查代码时不安装应用，也不覆盖已经获得辅助功能权限的调试版本。
DERIVED_DATA ?= $(CURDIR)/.build/xcode
XCODE_FLAGS = -quiet -project Clip3.xcodeproj -scheme Clip3 -destination 'generic/platform=macOS'
SWIFT_PATHS := Package.swift Sources Tests Scripts

# 只要本轮启动时已有本机配置，就算编译期间配置被移走也必须停止。
# local-release 和 release 共用一次构建，前者同时禁止无配置时的临时签名。
SIGNING_MODE := $(if $(wildcard Config/LocalSigning.sha1)$(filter local-release,$(MAKECMDGOALS)),required,optional)

.PHONY: check format lint test build release local-release readme-preview
check: lint test build release
local-release: release

# 本地和 CI 使用同一份配置。只遍历项目源码，跳过构建输出和个人文件。
format:
	swift format format --configuration .swift-format --in-place --recursive $(SWIFT_PATHS)

lint:
	swift format lint --configuration .swift-format --strict --recursive $(SWIFT_PATHS)

test:
	swift test

# 使用独立的程序入口离屏渲染示例。排除日常应用入口，避免启动菜单栏及后台采集。
PREVIEW_SOURCES := $(filter-out Sources/Clip3/Clip3App.swift,$(wildcard Sources/Clip3/*.swift Sources/Clip3Core/*.swift))
readme-preview:
	mkdir -p .build/tools docs/images
	xcrun swiftc -parse-as-library -swift-version 5 $(PREVIEW_SOURCES) Scripts/RenderReadme.swift -o .build/tools/clip3-readme
	.build/tools/clip3-readme docs/images/clip3.png zh-Hans
	.build/tools/clip3-readme docs/images/clip3-en.png en

# Xcode 编译 .app 的路径和 SwiftPM 编译测试的路径不同，两个都要检查。
# Debug 与 Release 使用各自的 DerivedData，以便并行构建也不会锁住同一个数据库。
build release: CONFIG = $(if $(filter release,$@),Release,Debug)
build release: APP = $(DERIVED_DATA)/$(CONFIG)/Build/Products/$(CONFIG)/Clip3.app
build release:
	@/bin/bash Scripts/LocalSigning.sh "$(SIGNING_MODE)"
	xcodebuild $(XCODE_FLAGS) -configuration $(CONFIG) -derivedDataPath "$(DERIVED_DATA)/$(CONFIG)" build
	plutil -lint "$(APP)/Contents/Info.plist"
	test "$$(plutil -extract CFBundleDisplayName raw "$(APP)/Contents/Info.plist")" = Clip3
	test "$$(plutil -extract CFBundleIdentifier raw "$(APP)/Contents/Info.plist")" = cn.likexin.clip3
	test -x "$(APP)/Contents/MacOS/Clip3"
	test -s "$(APP)/Contents/Resources/AppIcon.icns"
	cmp LICENSE "$(APP)/Contents/Resources/LICENSE"
	cmp ARTWORK.md "$(APP)/Contents/Resources/ARTWORK.md"
	@/bin/bash Scripts/LocalSigning.sh "$(SIGNING_MODE)" "$(CONFIG)" "$(APP)"
	@printf '%s\n' "$(APP)"
