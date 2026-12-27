.PHONY: all build icon test install uninstall release clean

all: build

build: Resources/AppIcon.icns
	./scripts/build.sh

icon: Resources/AppIcon.icns

Resources/AppIcon.icns: scripts/make_icon.swift
	swift scripts/make_icon.swift Resources/AppIcon.icns

test:
	./scripts/test.sh

install: build
	./scripts/install.sh

uninstall:
	./scripts/uninstall.sh

release: Resources/AppIcon.icns
	./scripts/build.sh --release

clean:
	rm -rf build dist
