# SPDX-License-Identifier: GPL-2.0-or-later
include $(GNUSTEP_MAKEFILES)/common.make

APP_NAME = Fieldnotes
Fieldnotes_MAIN_MODEL_FILE = MainMenu.gorm
Fieldnotes_PRINCIPAL_CLASS = NSApplication
Fieldnotes_HEADER_FILES = ObservationController.h
Fieldnotes_OBJC_FILES = ObservationController.m main.m
Fieldnotes_RESOURCE_FILES = Resources/MainMenu.gorm
ADDITIONAL_OBJCFLAGS += -std=gnu11 -Wall

include $(GNUSTEP_MAKEFILES)/application.make
