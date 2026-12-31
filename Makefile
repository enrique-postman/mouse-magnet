SWIFT := scripts/swift.sh

.PHONY: build release app test install uninstall clean

build:
	$(SWIFT) build

release:
	$(SWIFT) build -c release --product gesturebtn

app:
	scripts/build-app.sh

test:
	$(SWIFT) test

install:
	scripts/install.sh

uninstall:
	scripts/uninstall.sh

clean:
	rm -rf .build
