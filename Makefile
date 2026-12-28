.PHONY: app run test renders icon release install uninstall clean

app: ## Build build/Waft.app
	@scripts/bundle.sh

run: app
	@open build/Waft.app

test: ## Build and run every test
	@scripts/test.sh

renders: ## Draw every Mac model to build/renders
	@scripts/swift.sh build --product WaftRender
	@.build/debug/WaftRender build/renders

icon: ## Make the app icon again after changing it
	@scripts/icon.sh

release: ## Make build/release/Waft.zip
	@scripts/release.sh

install: app ## Copy Waft to the Applications folder and open it
	@scripts/install.sh

uninstall: ## Remove Waft, its helper and its settings
	@scripts/uninstall.sh

clean:
	@rm -rf .build build
