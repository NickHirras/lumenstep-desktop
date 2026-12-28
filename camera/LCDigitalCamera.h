// SPDX-License-Identifier: GPL-2.0-or-later
// Adapted from GNUstep Camera.app DigitalCamera.h
// Original Copyright (C) 2003-2004 Stefan Kleine Stegemann (GPL-2.0-or-later).
// Modernized for libgphoto2 2.5+ and made strictly read-only / non-destructive.
#pragma once
#import <Foundation/Foundation.h>

@class LCDigitalCameraFile;

@interface LCDigitalCamera : NSObject {
    NSString *name;
    NSString *portName;
    void *gpCamera;
    void *gpContext;
    NSLock *transferLock;
}

+ (BOOL)hardwareAccessDisabled;
// Why a camera that was seen at the last look is not listed, or nil.
+ (NSString *)problem;
+ (NSArray *)autodetectCamerasStatus:(NSString **)statusOut;

- (id)initWithName:(NSString *)aName
            atPort:(NSString *)aPortName
          gpCamera:(void *)aCamera
         gpContext:(void *)aContext;

- (NSString *)name;
- (NSString *)portName;

// Strictly non-destructive operations (upstream deleteFile: intentionally removed)
- (NSArray *)availableFiles;
- (NSData *)previewDataForFile:(LCDigitalCameraFile *)file;
- (NSData *)originalDataForFile:(LCDigitalCameraFile *)file;
@end

@interface LCDigitalCameraFile : NSObject {
    NSString *filename;
    NSString *folder;
    unsigned long long fileSize;
}

- (id)initWithFilename:(NSString *)aFilename
              inFolder:(NSString *)aFolder
              fileSize:(unsigned long long)size;
- (NSString *)filename;
- (NSString *)folder;
- (unsigned long long)fileSize;
@end
