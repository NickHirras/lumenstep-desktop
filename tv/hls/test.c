/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Plays a channel for some seconds, and on a busy computer for up to three times
 * as long, until its quality has changed often enough to tell.
 * Usage: lumen-tv-hls-test ADDRESS SECONDS [installed] */
#include "gsthlselements.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHANGES 3

static int criticals;

static void
said (const char *domain, GLogLevelFlags level, const char *text, gpointer data)
{
  (void) data;
  if (level & G_LOG_LEVEL_CRITICAL)
    criticals++;
  fprintf (stderr, "%s: %s\n", domain ? domain : "", text);
}

static void
added (GstBin * bin, GstBin * sub, GstElement * element, gpointer data)
{
  (void) bin;
  (void) sub;
  GstElementFactory *factory = gst_element_get_factory (element);
  const char *kind = factory ? gst_element_factory_get_metadata (factory,
      GST_ELEMENT_METADATA_KLASS) : NULL;
  if (kind && strstr (kind, "Demuxer/Adaptive"))
    *(const char **) data = GST_OBJECT_NAME (factory);
}

int
main (int argc, char **argv)
{
  if (argc < 3)
    return 2;
  gst_init (NULL, NULL);
  g_log_set_default_handler (said, NULL);
  gboolean installed = argc > 3 && !strcmp (argv[3], "installed");
  if (!installed && !lw_hls_demux_register ()) {
    puts ("FAIL: Watch's demuxer is for another GStreamer");
    return 1;
  }

  const char *used = "none";
  GstElement *play = gst_element_factory_make ("playbin", NULL);
  GstElement *video = gst_element_factory_make ("fakesink", NULL);
  GstElement *audio = gst_element_factory_make ("fakesink", NULL);
  g_object_set (video, "sync", TRUE, NULL);
  g_object_set (audio, "sync", TRUE, NULL);
  g_object_set (play, "uri", argv[1], "video-sink", video, "audio-sink", audio, NULL);
  g_signal_connect (play, "deep-element-added", G_CALLBACK (added), &used);
  GstBus *bus = gst_element_get_bus (play);
  gst_element_set_state (play, GST_STATE_PLAYING);

  gint64 start = g_get_monotonic_time (), wait = atoi (argv[2]) * G_USEC_PER_SEC;
  int changes = -1, rate = 0, bitrate;
  gboolean failed = FALSE;
  while (!failed && g_get_monotonic_time () - start < (changes < CHANGES ? 3 * wait : wait)) {
    GstMessage *message = gst_bus_timed_pop (bus, 100 * GST_MSECOND);
    if (!message)
      continue;
    const GstStructure *about = gst_message_get_structure (message);
    if (GST_MESSAGE_TYPE (message) == GST_MESSAGE_ERROR ||
        GST_MESSAGE_TYPE (message) == GST_MESSAGE_EOS) {
      failed = TRUE;
      printf ("Ended early: %s\n", GST_MESSAGE_TYPE_NAME (message));
    } else if (GST_MESSAGE_TYPE (message) == GST_MESSAGE_ELEMENT && about &&
        gst_structure_has_field (about, "manifest-uri") &&
        gst_structure_get_int (about, "bitrate", &bitrate) && bitrate != rate) {
      rate = bitrate;
      changes++;
    }
    gst_message_unref (message);
  }
  gst_element_set_state (play, GST_STATE_NULL);
  gst_object_unref (bus);

  const char *wanted = installed ? "hlsdemux" : "lumenhlsdemux";
  gboolean passed = !failed && !criticals && changes >= CHANGES && !strcmp (used, wanted);
  printf ("%s: %s, %d changes of quality, %d complaints from GStreamer\n",
      passed ? "PASS" : "FAIL", used, changes, criticals);
  gst_object_unref (play);
  return !passed;
}
