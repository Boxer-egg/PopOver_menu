APP_NAME = PopOverMenu
BUILD_DIR = .build
RELEASE_BIN = $(BUILD_DIR)/release/$(APP_NAME)
APP_BUNDLE = $(APP_NAME).app
CONTENTS_DIR = $(APP_BUNDLE)/Contents
MACOS_DIR = $(CONTENTS_DIR)/MacOS
RESOURCES_DIR = $(CONTENTS_DIR)/Resources

.PHONY: all build app sign clean run run-cli

all: app sign

build:
	swift build -c release

app: build
	rm -rf $(APP_BUNDLE)
	mkdir -p $(MACOS_DIR)
	mkdir -p $(RESOURCES_DIR)
	cp $(RELEASE_BIN) $(MACOS_DIR)/
	cp Sources/PopOverMenu/Resources/Info.plist $(CONTENTS_DIR)/
	# 如果有资源文件，可以在这里拷贝
	# cp -R Sources/PopOverMenu/Resources/Assets.xcassets $(RESOURCES_DIR)/

sign:
	codesign --force --deep --sign - $(APP_BUNDLE)

run: all
	open $(APP_BUNDLE)

run-cli: build
	$(RELEASE_BIN)

clean:
	rm -rf $(BUILD_DIR) $(APP_BUNDLE)
