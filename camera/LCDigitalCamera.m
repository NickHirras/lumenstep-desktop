// SPDX-License-Identifier: GPL-2.0-or-later
// Adapted from GNUstep Camera.app DigitalCamera.m
// Original Copyright (C) 2003-2004 Stefan Kleine Stegemann (GPL-2.0-or-later).
// Modernized for libgphoto2 2.5+ and restricted to non-destructive read-only access.

#import "LCDigitalCamera.h"
#include <gphoto2/gphoto2.h>
#include <stdlib.h>
#include <string.h>

@implementation LCDigitalCameraFile

- (id)initWithFilename:(NSString *)aFilename
              inFolder:(NSString *)aFolder
              fileSize:(unsigned long long)size {
    self = [super init];
    if (!self) return nil;
    filename = [aFilename copy];
    folder = [aFolder copy];
    fileSize = size;
    return self;
}

- (void)dealloc {
    [filename release];
    [folder release];
    [super dealloc];
}

- (NSString *)filename { return filename; }
- (NSString *)folder { return folder; }
- (unsigned long long)fileSize { return fileSize; }
@end

@implementation LCDigitalCamera

+ (BOOL)hardwareAccessDisabled {
    const char *env = getenv("LUMEN_CAMERA_NO_HARDWARE");
    return (env && env[0] && strcmp(env, "0") != 0);
}

+ (NSArray *)autodetectCamerasStatus:(NSString **)statusOut {
    if ([self hardwareAccessDisabled]) {
        if (statusOut) {
            *statusOut = @"USB camera probing disabled (sandbox / no-hardware mode)";
        }
        return [NSArray array];
    }

    NSMutableArray *cameras = [NSMutableArray array];
    GPContext *ctx = gp_context_new();
    CameraList *list = NULL;
    CameraAbilitiesList *abilities = NULL;
    GPPortInfoList *ports = NULL;

    if (gp_list_new(&list) < GP_OK) {
        if (ctx) gp_context_unref(ctx);
        if (statusOut) *statusOut = @"libgphoto2 list initialization failed";
        return cameras;
    }

    int count = gp_camera_autodetect(list, ctx);
    if (count <= 0) {
        if (statusOut) {
            *statusOut = @"No USB/PTP digital camera connected";
        }
        gp_list_free(list);
        if (ctx) gp_context_unref(ctx);
        return cameras;
    }

    if (gp_abilities_list_new(&abilities) == GP_OK &&
        gp_abilities_list_load(abilities, ctx) == GP_OK &&
        gp_port_info_list_new(&ports) == GP_OK &&
        gp_port_info_list_load(ports) >= GP_OK) {
        for (int i = 0; i < count; i++) {
            const char *model = NULL;
            const char *port = NULL;
            if (gp_list_get_name(list, i, &model) < GP_OK ||
                gp_list_get_value(list, i, &port) < GP_OK ||
                !model || !port) {
                continue;
            }
            Camera *cam = NULL;
            if (gp_camera_new(&cam) < GP_OK) continue;

            int mIdx = gp_abilities_list_lookup_model(abilities, model);
            CameraAbilities ab;
            if (mIdx >= GP_OK && gp_abilities_list_get_abilities(abilities, mIdx, &ab) == GP_OK) {
                gp_camera_set_abilities(cam, ab);
            }
            int pIdx = gp_port_info_list_lookup_path(ports, port);
            GPPortInfo pi;
            if (pIdx >= GP_OK && gp_port_info_list_get_info(ports, pIdx, &pi) == GP_OK) {
                gp_camera_set_port_info(cam, pi);
            }
            if (gp_camera_init(cam, ctx) == GP_OK) {
                LCDigitalCamera *wrapped = [[[LCDigitalCamera alloc]
                    initWithName:[NSString stringWithUTF8String:model]
                          atPort:[NSString stringWithUTF8String:port]
                        gpCamera:cam
                       gpContext:ctx] autorelease];
                [cameras addObject:wrapped];
            }
            gp_camera_unref(cam);
        }
    }

    if (ports) gp_port_info_list_free(ports);
    if (abilities) gp_abilities_list_free(abilities);
    gp_list_free(list);
    if (ctx) gp_context_unref(ctx);

    if (statusOut) {
        if ([cameras count] > 0) {
            *statusOut = [NSString stringWithFormat:@"%lu USB/PTP camera(s) ready",
                (unsigned long)[cameras count]];
        } else {
            *statusOut = @"No accessible USB/PTP digital camera found";
        }
    }
    return cameras;
}

- (id)initWithName:(NSString *)aName
            atPort:(NSString *)aPortName
          gpCamera:(void *)aCamera
         gpContext:(void *)aContext {
    self = [super init];
    if (!self) return nil;
    name = [aName copy];
    portName = [aPortName copy];
    gpCamera = aCamera;
    gpContext = aContext;
    if (gpCamera) gp_camera_ref((Camera *)gpCamera);
    if (gpContext) gp_context_ref((GPContext *)gpContext);
    return self;
}

- (void)dealloc {
    [name release];
    [portName release];
    if (gpCamera) {
        gp_camera_exit((Camera *)gpCamera, (GPContext *)gpContext);
        gp_camera_unref((Camera *)gpCamera);
    }
    if (gpContext) gp_context_unref((GPContext *)gpContext);
    [super dealloc];
}

- (NSString *)name { return name; }
- (NSString *)portName { return portName; }

- (void)_collectFilesInto:(NSMutableArray *)array startingAtFolder:(NSString *)folderPath {
    if (!gpCamera) return;
    CameraList *files = NULL;
    if (gp_list_new(&files) == GP_OK) {
        if (gp_camera_folder_list_files((Camera *)gpCamera, [folderPath UTF8String],
                                        files, (GPContext *)gpContext) == GP_OK) {
            int n = gp_list_count(files);
            for (int i = 0; i < n; i++) {
                const char *fname = NULL;
                if (gp_list_get_name(files, i, &fname) == GP_OK && fname) {
                    CameraFileInfo finfo;
                    unsigned long long sz = 0;
                    if (gp_camera_file_get_info((Camera *)gpCamera, [folderPath UTF8String],
                                                fname, &finfo, (GPContext *)gpContext) == GP_OK &&
                        (finfo.file.fields & GP_FILE_INFO_SIZE)) {
                        sz = (unsigned long long)finfo.file.size;
                    }
                    LCDigitalCameraFile *item = [[[LCDigitalCameraFile alloc]
                        initWithFilename:[NSString stringWithUTF8String:fname]
                                inFolder:folderPath
                                fileSize:sz] autorelease];
                    [array addObject:item];
                }
            }
        }
        gp_list_free(files);
    }

    CameraList *subdirs = NULL;
    if (gp_list_new(&subdirs) == GP_OK) {
        if (gp_camera_folder_list_folders((Camera *)gpCamera, [folderPath UTF8String],
                                          subdirs, (GPContext *)gpContext) == GP_OK) {
            int n = gp_list_count(subdirs);
            for (int i = 0; i < n; i++) {
                const char *sub = NULL;
                if (gp_list_get_name(subdirs, i, &sub) == GP_OK && sub) {
                    NSString *child = [folderPath isEqualToString:@"/"]
                        ? [NSString stringWithFormat:@"/%s", sub]
                        : [NSString stringWithFormat:@"%@/%s", folderPath, sub];
                    [self _collectFilesInto:array startingAtFolder:child];
                }
            }
        }
        gp_list_free(subdirs);
    }
}

- (NSArray *)availableFiles {
    NSMutableArray *result = [NSMutableArray array];
    [self _collectFilesInto:result startingAtFolder:@"/"];
    return result;
}

- (NSData *)previewDataForFile:(LCDigitalCameraFile *)file {
    if (!gpCamera || !file) return nil;
    CameraFile *gpFile = NULL;
    if (gp_file_new(&gpFile) < GP_OK) return nil;
    NSData *out = nil;
    if (gp_camera_file_get((Camera *)gpCamera,
                           [[file folder] UTF8String],
                           [[file filename] UTF8String],
                           GP_FILE_TYPE_PREVIEW,
                           gpFile,
                           (GPContext *)gpContext) == GP_OK) {
        const char *bytes = NULL;
        unsigned long len = 0;
        if (gp_file_get_data_and_size(gpFile, &bytes, &len) == GP_OK && bytes && len > 0) {
            out = [NSData dataWithBytes:bytes length:len];
        }
    }
    gp_file_unref(gpFile);
    return out;
}

- (BOOL)downloadFile:(LCDigitalCameraFile *)file toPath:(NSString *)destination error:(NSString **)errorOut {
    if (!gpCamera || !file || ![destination length]) {
        if (errorOut) *errorOut = @"Invalid camera download parameters";
        return NO;
    }
    CameraFile *gpFile = NULL;
    if (gp_file_new(&gpFile) < GP_OK) {
        if (errorOut) *errorOut = @"Failed to allocate libgphoto2 file handle";
        return NO;
    }
    int r = gp_camera_file_get((Camera *)gpCamera,
                               [[file folder] UTF8String],
                               [[file filename] UTF8String],
                               GP_FILE_TYPE_NORMAL,
                               gpFile,
                               (GPContext *)gpContext);
    BOOL ok = NO;
    if (r == GP_OK) {
        r = gp_file_save(gpFile, [destination fileSystemRepresentation]);
        ok = (r == GP_OK);
    }
    if (!ok && errorOut) {
        *errorOut = [NSString stringWithFormat:@"libgphoto2 read failed: %s", gp_result_as_string(r)];
    }
    gp_file_unref(gpFile);
    return ok;
}

@end
