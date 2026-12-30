# Watch's HLS demuxer

GStreamer's `hlsdemux`, with one fix. Channels in several qualities with separate, encrypted sound crashed Watch: the demuxer handed on the last decrypted buffer of a segment and still pointed at it, and a change of quality during that moment freed it a second time.

The files are those of `ext/hls` and `gst-libs/gst` in gst-plugins-bad 1.28.2, as Ubuntu ships them in 1.28.2-1ubuntu1.3. The change is in `gst_hls_demux_finish_fragment` in `gsthlsdemux.c`. `gsthlselements.h` and `register.c` are ours: they give the type its own name and register it as `lumenhlsdemux`, above the installed `hlsdemux`. With a GStreamer of another series Watch uses the installed one.

`bash tv/run hls` plays such a channel under Valgrind while its quality goes up and down. `bash tv/run hls-installed` does the same with the installed demuxer, and says whether the bug is still there.

**These files get no updates from Ubuntu.** When Ubuntu changes `ext/hls`, the two libraries it uses, or moves to another series, take the new files and put the fix back. Delete this directory, its lines in `tv/build.sh` and the call in `LWEngine.m` once `hls-installed` passes several times in a row with a GStreamer that has the fix.
