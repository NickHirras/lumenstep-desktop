# Record the LumenStep tour

Run `./lumen video` from the checkout with rootless Podman. The initial image build downloads wf-recorder and FFmpeg. Capture runs offline on a private 1600 × 1000 Wayland seat using the desktop’s fictional fixtures. It needs no host screen, microphone or personal profile.

[record.py](record.py) warms the apps, drives a virtual pointer and keyboard, checks focus and records seven takes. The tour opens Files, switches its layout from the global menu, inspects a calendar event, searches Contacts, flags mail, visits the Store, edits a document and changes the wallpaper.

[encode](encode) joins the takes, adds opening and closing titles and shortens pauses by playing at about 1.19× speed. The silent 1280 × 800 H.264 MP4 uses 24 fps, CRF 23, the slow preset, 4:2:0 video and fast-start metadata. The script checks that FFmpeg can decode the complete result before copying it and a WebP poster here.

Use `bash docs/video/run --encode-only` to reuse the takes in `build/video/`. Review the result after UI changes, especially menu positions and dialog timing. The README links directly to the MP4. The [standalone player](index.html) can be served with the MP4 and poster from any static site.
