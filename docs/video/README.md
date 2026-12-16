# Record the LumenStep tour

Run `./lumen video` from the checkout with rootless Podman. The initial image build downloads wf-recorder and FFmpeg. Capture runs offline on a private 1600 × 1000 Wayland seat using the desktop’s fictional fixtures. It needs no host screen, microphone or personal profile.

[record.py](record.py) drives a virtual pointer and keyboard. The tour previews a file with Space, navigates to the next document, opens a calendar event, searches Contacts, flags mail, visits the Store, names a draft from its first line and finds both occurrences of “shore” in FieldNotes.md. It switches from light to dark and back through the Appearance page, checking the live color setting after each change. The final demonstration opens Screenshot & Recording with Print Screen, selects Window and switches to Record without starting a recording.

The test shell exports its menu applications and Wayland IDs to `build/video/video-apps.json`. The recorder launches each through the shell and verifies that its window has focus. New menu entries automatically get a short take. Add a branch in the catalog loop or an entry in `targets` for a specific interaction. Terminal runs a colorized directory listing in its interactive shell. ProjectCenter and Gorm share a take that opens the Fieldnotes interface. Only use fictional data and actions that are safe in the disposable session.

[encode](encode) reads the ordered `build/video/scenes` manifest from a successful capture. It joins the takes, adds opening and closing titles and plays them at about 1.19× speed. The silent 1280 × 800 H.264 MP4 uses 24 fps, CRF 23, the slow preset, 4:2:0 video and fast-start metadata. The script checks that FFmpeg can decode the complete result before copying it and a WebP poster here.

Use `bash docs/video/run --encode-only` to reuse the takes. Review the matching PNG at the end of each take and the finished video after UI changes, especially menu positions and dialog timing. The README poster and watch link open the [hosted player](https://lumenstep.org/video/). The [standalone player](index.html) can be served with the MP4 and poster from any static site.
