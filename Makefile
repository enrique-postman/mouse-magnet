SWIFT := scripts/swift.sh

.PHONY: build release test install uninstall clean

build:
	$(SWIFT) build

release:
	$(SWIFT) build -c release --product gesturebtn

test:
	$(SWIFT) test

install:
	scripts/install.sh

uninstall:
	scripts/uninstall.sh

clean:
	rm -rf .build
