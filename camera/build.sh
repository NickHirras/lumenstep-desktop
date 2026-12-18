#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

app=build/camera/LumenCamera.app
mkdir -p "$app/Resources"

cat > "$app/Resources/Info-gnustep.plist" <<'PLIST'
{
    NSExecutable = LumenCamera;
    NSPrincipalClass = NSApplication;
    ApplicationName = "Camera";
    ApplicationDescription = "Modern native GNUstep Camera & photo importer for LumenStep (modernizing Camera.app)";
    NSTypes = (
        {
            NSUnixExtensions = ( "jpg", "jpeg", "png", "tif", "tiff" );
            NSRole = Viewer;
            NSHumanReadableName = "Camera Image";
        }
    );
}
PLIST

flags="$(gnustep-config --objc-flags) -std=gnu11 -Wall -Icamera $(pkg-config --cflags libgphoto2 libexif libv4l2)"
libs="$(gnustep-config --gui-libs) $(pkg-config --libs libgphoto2 libexif libv4l2) -lm"

gcc $flags -o "$app/LumenCamera" \
    camera/main.m camera/LCDigitalCamera.m camera/LCWebcam.m camera/LCModels.m camera/LCViews.m \
    $libs
rm -f "$app/LumenCamera.d"
chmod 755 "$app/LumenCamera"

if [[ "${1:-}" == "--with-tests" ]]; then
    gcc $flags -o build/camera/lumen-camera-tests \
        camera/tests_camera.m camera/LCDigitalCamera.m camera/LCWebcam.m camera/LCModels.m \
        $libs
    rm -f build/camera/lumen-camera-tests.d
    chmod 755 build/camera/lumen-camera-tests
    gcc $flags -o build/camera/camera-workflows camera/workflow_tests.m \
        camera/LCDigitalCamera.m camera/LCWebcam.m camera/LCModels.m camera/LCViews.m $libs
    rm -f build/camera/camera-workflows.d
    echo "Built $app/LumenCamera and build/camera/lumen-camera-tests"
else
    echo "Built $app/LumenCamera"
fi
