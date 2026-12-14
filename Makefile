DEVELOPER_DIR := /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR

NAME := T-Sign
VERSION := 2.2.0
SCHEME := T-Sign
SIM_ID := 3C61A582-4CEF-4AB4-8336-1CAE5C7BD506
DERIVED := $(CURDIR)/.build/DerivedData

.PHONY: all certs icons project test ipa clean

all: certs icons project ipa

certs:
	chmod +x scripts/fetch_backloop_cert.sh
	./scripts/fetch_backloop_cert.sh

icons:
	python3 scripts/generate_icons.py

project:
	xcodegen generate

test:
	xcodebuild test \
		-project $(NAME).xcodeproj \
		-scheme $(SCHEME) \
		-destination "platform=iOS Simulator,id=$(SIM_ID)" \
		-derivedDataPath $(DERIVED)

ipa:
	rm -rf $(CURDIR)/build/Payload $(CURDIR)/build/$(NAME)-$(VERSION).ipa
	xcodebuild build \
		-project $(NAME).xcodeproj \
		-scheme $(SCHEME) \
		-configuration Release \
		-destination "generic/platform=iOS" \
		-derivedDataPath $(DERIVED) \
		CODE_SIGNING_ALLOWED=NO \
		CODE_SIGNING_REQUIRED=NO \
		CODE_SIGN_IDENTITY=""
	mkdir -p $(CURDIR)/build/Payload
	cp -R "$(DERIVED)/Build/Products/Release-iphoneos/$(NAME).app" "$(CURDIR)/build/Payload/$(NAME).app"
	chmod -R 0755 "$(CURDIR)/build/Payload/$(NAME).app"
	if [ -d "$(CURDIR)/build/Payload/$(NAME).app/PlugIns" ]; then \
		find "$(CURDIR)/build/Payload/$(NAME).app/PlugIns" -maxdepth 1 -name "*.appex" -exec codesign --force --sign - --timestamp=none {} \; ; \
	fi
	codesign --force --sign - --timestamp=none "$(CURDIR)/build/Payload/$(NAME).app"
	ditto -c -k --sequesterRsrc --keepParent "$(CURDIR)/build/Payload" "$(CURDIR)/build/$(NAME)-$(VERSION).ipa"
	cp "$(CURDIR)/build/$(NAME)-$(VERSION).ipa" "/Users/steven/Downloads/$(NAME)-$(VERSION).ipa"
	@echo "[T-Sign] Built IPA at $(CURDIR)/build/$(NAME)-$(VERSION).ipa"

clean:
	rm -rf $(CURDIR)/.build $(CURDIR)/build $(CURDIR)/$(NAME).xcodeproj
