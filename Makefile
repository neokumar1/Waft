.PHONY: app run test renders icon install uninstall clean

app: ## Build build/Waft.app
	@scripts/bundle.sh

run: app
	@open build/Waft.app

test:
	@scripts/swift.sh build --build-tests
	@scripts/swift.sh test --skip-build

renders: ## Draw every Mac model to build/renders
	@scripts/swift.sh build --product WaftRender
	@.build/debug/WaftRender build/renders

icon:
	@rm -rf build/AppIcon.iconset && mkdir -p build/AppIcon.iconset
	@scripts/swift.sh scripts/make-icon.swift build/AppIcon.iconset
	@iconutil -c icns build/AppIcon.iconset -o Support/AppIcon.icns

install: app ## Copy Waft to the Applications folder and open it
	@scripts/install.sh

uninstall: ## Remove Waft, its helper and its settings
	@scripts/uninstall.sh

clean:
	@rm -rf .build build
