# SPDX-License-Identifier: GPL-2.0-or-later
FLAGS := $(shell gnustep-config --objc-flags) -std=gnu11
LIBS := $(shell gnustep-config --gui-libs)
T := build/Lumen.theme
A := build/Gallery.app
.PHONY: build test kit-test run clean
build: $(T)/Lumen $(A)/Gallery
$(T)/Lumen: theme/Lumen.m theme/Info-gnustep.plist theme/images.sh kit/LumenKit.h kit/LumenDisk.h kit/LumenDisk.inc kit/LumenWaiting.h kit/LumenStall.h kit/LumenAccessibleCollection.h kit/LumenTokens.h kit/LumenWidgetPin.h kit/LumenCast.h kit/LumenFling.h kit/LumenScroll.h kit/LumenMotion.h
	mkdir -p $(T)/Resources/ThemeImages
	cp theme/Info-gnustep.plist $(T)/Resources/
	sh theme/images.sh $(T)/Resources/ThemeImages
	gcc $(FLAGS) -shared -o $@ $< $(LIBS)
$(A)/Gallery: gallery/main.m $(wildcard kit/Lumen*.h kit/Lumen*.inc gallery/*.inc) files/FieldNotes.rtf
	mkdir -p $(A)/Resources
	cp files/FieldNotes.rtf $(A)/Resources/
	echo '{ NSExecutable = Gallery; NSPrincipalClass = NSApplication; }' > $(A)/Resources/Info-gnustep.plist
	gcc $(FLAGS) -o $@ $< $(LIBS)
run: build
	$(A)/Gallery
kit-test: $(T)/Lumen
	xvfb-run -a -s '-noreset -screen 0 1280x900x24' bash kit/test
test: build kit-test
	gcc $(FLAGS) -o build/probe gallery/probe.m $(LIBS)
	xvfb-run -a -s '-screen 0 1280x900x24' bash test.sh
clean:
	rm -rf build
