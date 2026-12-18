// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#include "LumenTokens.h"

/* Physical grid lines, in reading order for LTR. Both neighbors refer to
 * the same line, even on odd-sized and fractionally scaled outputs. */
enum tile_layout { PAIR, STACK, QUARTERS, WIDE, NARROW, THIRDS, MAIN_LEFT,
	MAIN_RIGHT, FULL, LAYOUTS };
struct tile_cell {
	int l, t, r, b;
	const char *position;
};
static const struct tile_layout_spec {
	const char *name;
	int count;
	struct tile_cell cells[4];
} layouts[] = {
	[PAIR] = {"Side by side", 2, {{0,0,1,2,"left"}, {1,0,3,2,"right"}}},
	[STACK] = {"Stacked", 2, {{0,0,3,1,"top"}, {0,1,3,2,"bottom"}}},
	[QUARTERS] = {"Quarters", 4, {{0,0,1,1,"top left"}, {1,0,3,1,"top right"},
		{0,1,1,2,"bottom left"}, {1,1,3,2,"bottom right"}}},
	[WIDE] = {"Wide and narrow", 2, {{0,0,1,2,"wide left"}, {1,0,3,2,"right"}}},
	[NARROW] = {"Narrow and wide", 2, {{0,0,1,2,"left"}, {1,0,3,2,"wide right"}}},
	[THIRDS] = {"Three columns", 3, {{0,0,1,2,"left"}, {1,0,2,2,"middle"}, {2,0,3,2,"right"}}},
	[MAIN_LEFT] = {"Main and two companions", 3, {{0,0,1,2,"left"}, {1,0,3,1,"top right"},
		{1,1,3,2,"bottom right"}}},
	[MAIN_RIGHT] = {"Two companions and main", 3, {{0,0,1,1,"top left"}, {1,0,3,2,"right"},
		{0,1,1,2,"bottom left"}}},
	[FULL] = {"Maximize", 1, {{0,0,3,2,"whole screen"}}},
};

/* Fixed point for the wire format. A zero group means floating. */
#define TILE_UNIT 6000000
struct tile {
	unsigned group;
	int layout, cell, cut[3]; /* x1, x2, y */
};

static inline struct tile
tile_default(int layout, int cell)
{
	int third = TILE_UNIT / 3;
	int first = layout == WIDE ? 2 * third :
		(layout == NARROW || layout == THIRDS ? third : TILE_UNIT / 2);
	return (struct tile){0, layout, cell, {first, 2 * third, TILE_UNIT / 2}};
}

static inline int
tile_line(int length, int cut)
{
	return ((int64_t)length * cut + TILE_UNIT / 2) / TILE_UNIT;
}

static inline struct wlr_box
tile_box(struct tile tile, struct wlr_box area)
{
	struct tile_cell c = layouts[tile.layout].cells[tile.cell];
	int x[] = {0, tile_line(area.width, tile.cut[0]),
		tile_line(area.width, tile.cut[1]), area.width};
	int y[] = {0, tile_line(area.height, tile.cut[2]), area.height};
	return (struct wlr_box){area.x + x[c.l], area.y + y[c.t],
		x[c.r] - x[c.l], y[c.b] - y[c.t]};
}

static inline int
tile_order(int layout, int index, bool rtl)
{
	if (!rtl || layout == STACK) return index;
	if (layout == QUARTERS) return index ^ 1;
	if (layout == MAIN_LEFT || layout == MAIN_RIGHT) return index == 2 ? 2 : 1 - index;
	return layouts[layout].count - 1 - index;
}
