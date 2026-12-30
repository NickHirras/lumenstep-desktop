/* SPDX-License-Identifier: LGPL-2.1-or-later */
/* Stands in for the header of GStreamer's whole HLS plug-in, of which Watch
 * takes only the demuxer. The names keep its type apart from the installed
 * plug-in's, which other elements of the process may still load. */
#ifndef LW_HLS_ELEMENTS_H
#define LW_HLS_ELEMENTS_H

#include <gst/gst.h>

#define GstHLSDemux LWHLSDemux
#define GstHLSDemuxClass LWHLSDemuxClass
#define hls_element_init(plugin) ((void) (plugin))

GST_ELEMENT_REGISTER_DECLARE (hlsdemux);
GST_DEBUG_CATEGORY_EXTERN (hls_debug);

/* Has playback prefer Watch's demuxer to the installed one. FALSE where the
 * installed GStreamer is of another series than the one it was built for. */
gboolean lw_hls_demux_register (void);

#endif
