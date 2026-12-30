/* SPDX-License-Identifier: LGPL-2.1-or-later */
#include "gsthlselements.h"
#include "gsthlsdemux.h"

GST_DEBUG_CATEGORY (hls_debug);

gboolean
lw_hls_demux_register (void)
{
  guint major, minor, micro, nano;
  gst_version (&major, &minor, &micro, &nano);
  /* libgstadaptivedemux promises nothing about its structures from one
   * series to the next. */
  if (major != GST_VERSION_MAJOR || minor != GST_VERSION_MINOR)
    return FALSE;
  GST_DEBUG_CATEGORY_INIT (hls_debug, "hls", 0, "HTTP Live Streaming (HLS)");
  return gst_element_register (NULL, "lumenhlsdemux", GST_RANK_PRIMARY + 1,
      GST_TYPE_HLS_DEMUX);
}
