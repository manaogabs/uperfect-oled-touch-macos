PREFIX ?= $(HOME)/.local/bin

.PHONY: all install uninstall

all: oled-touch

oled-touch: src/usb_bridge.c src/usb_bridge.h src/main.swift
	clang -O2 -c src/usb_bridge.c -o usb_bridge.o
	swiftc -O -import-objc-header src/usb_bridge.h src/main.swift usb_bridge.o \
		-framework AppKit -framework QuartzCore -framework IOKit -framework CoreFoundation -framework CoreGraphics \
		-o oled-touch
	rm -f usb_bridge.o

install: oled-touch
	mkdir -p "$(PREFIX)"
	cp oled-touch "$(PREFIX)/oled-touch"
	chmod +x "$(PREFIX)/oled-touch"

uninstall:
	rm -f "$(PREFIX)/oled-touch"
