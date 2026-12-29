APP_NAME = PopOverMenu
BUILD_DIR = .build
RELEASE_BIN = $(BUILD_DIR)/release/$(APP_NAME)
LOCAL_BUNDLE = $(APP_NAME).app
INSTALL_BUNDLE = /Applications/$(APP_NAME).app
LSREGISTER = /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# 默认优先使用本机已导入的自签名证书（保证重编译后 TCC 权限不失效）；若无则回退 ad-hoc (-)
# 可通过 make CODESIGN_IDENTITY="其他证书名" 覆盖
PREFERRED_IDENTITY ?= Spk Local Code Signing
CODESIGN_IDENTITY = $(shell security find-identity 2>/dev/null | grep -q '$(PREFERRED_IDENTITY)' && echo '$(PREFERRED_IDENTITY)' || echo '-')

VERSION = $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Sources/PopOverMenu/Resources/Info.plist)
ARCH = $(shell uname -m)
DIST_DIR = dist
DIST_APP = $(DIST_DIR)/PopOverMenu.app
DIST_ZIP = $(DIST_DIR)/PopOverMenu-$(VERSION)-macos-$(ARCH).zip

.PHONY: all build test app sign install run run-cli dist clean

all: install

build:
	swift build -c release

test:
	swift test

app: build
	rm -rf $(LOCAL_BUNDLE)
	mkdir -p $(LOCAL_BUNDLE)/Contents/MacOS $(LOCAL_BUNDLE)/Contents/Resources
	cp $(RELEASE_BIN) $(LOCAL_BUNDLE)/Contents/MacOS/
	cp Sources/PopOverMenu/Resources/Info.plist $(LOCAL_BUNDLE)/Contents/

sign:
	codesign --force --deep --sign "$(CODESIGN_IDENTITY)" $(LOCAL_BUNDLE)

# macOS 27 白名单收纳要求应用位于 /Applications 且 LaunchServices 解析到同一路径
install: build
	rm -rf $(INSTALL_BUNDLE)
	mkdir -p $(INSTALL_BUNDLE)/Contents/MacOS $(INSTALL_BUNDLE)/Contents/Resources
	cp $(RELEASE_BIN) $(INSTALL_BUNDLE)/Contents/MacOS/
	cp Sources/PopOverMenu/Resources/Info.plist $(INSTALL_BUNDLE)/Contents/
	codesign --force --deep --sign "$(CODESIGN_IDENTITY)" $(INSTALL_BUNDLE)
	-$(LSREGISTER) -u "$(CURDIR)/$(LOCAL_BUNDLE)" 2>/dev/null || true
	$(LSREGISTER) -f $(INSTALL_BUNDLE)
	@echo "已安装到 $(INSTALL_BUNDLE)（签名身份：$(CODESIGN_IDENTITY)）"

run: install
	-pkill -x $(APP_NAME) 2>/dev/null || true
	sleep 0.5
	open -n $(INSTALL_BUNDLE)

run-cli: build
	$(RELEASE_BIN)

# 本地打包发布 zip（不污染仓库根目录的 .app；签名沿用稳定证书检测逻辑）
dist: build
	rm -rf $(DIST_DIR)
	mkdir -p $(DIST_APP)/Contents/MacOS $(DIST_APP)/Contents/Resources
	cp $(RELEASE_BIN) $(DIST_APP)/Contents/MacOS/
	cp Sources/PopOverMenu/Resources/Info.plist $(DIST_APP)/Contents/
	codesign --force --deep --sign "$(CODESIGN_IDENTITY)" $(DIST_APP)
	codesign --verify --deep --strict $(DIST_APP)
	ditto -c -k --sequesterRsrc --keepParent $(DIST_APP) $(DIST_ZIP)
	shasum -a 256 $(DIST_ZIP) > $(DIST_ZIP).sha256
	@echo "已生成发布包：$(DIST_ZIP)"
	@cat $(DIST_ZIP).sha256

clean:
	rm -rf $(BUILD_DIR) $(DIST_DIR)
