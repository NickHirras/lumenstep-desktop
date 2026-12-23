// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the greeter's connector check with disposable sysfs layouts.
#include <assert.h>
#include <sys/stat.h>
#include "greeter-gpu.h"

int main(void)
{
	assert(!lumen_writeback_only("missing", "card0"));
	assert(!lumen_writeback_only(".", "card0"));
	assert(mkdir("card0-Writeback-1", 0700) == 0);
	assert(mkdir("card1-eDP-1", 0700) == 0);
	assert(lumen_writeback_only(".", "card0"));
	assert(!lumen_writeback_only(".", "card1"));
	// Don't assume card numbering, and preserve ports without a monitor.
	assert(mkdir("card12-Writeback-3", 0700) == 0);
	assert(lumen_writeback_only(".", "card12"));
	assert(mkdir("card12-HDMI-A-1", 0700) == 0);
	assert(!lumen_writeback_only(".", "card12"));
	assert(mkdir("card0-DP-1", 0700) == 0);
	assert(!lumen_writeback_only(".", "card0"));
	return 0;
}
