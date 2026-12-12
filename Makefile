.PHONY: help app install test icon run clean

help:       ## List the targets
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/'

app:        ## Build build/Cadence.app
	scripts/build-app.sh

install:    ## Build and install to /Applications, then launch
	scripts/install.sh

test:       ## Run unit tests
	swift test

icon:       ## Regenerate Resources/AppIcon.icns
	scripts/make-icon.sh

run: app    ## Build and launch from build/
	open build/Cadence.app

clean:      ## Remove the build output
	rm -rf .build build
