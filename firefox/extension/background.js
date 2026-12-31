// SPDX-License-Identifier: GPL-2.0-or-later
"use strict";

const SYSTEM_THEME = "default-theme@mozilla.org";
const HOST = "lumenstep_folio";
const colorRoles = [
  "background", "toolbar", "foreground", "accent", "accentText",
  "field", "muted", "border", "selection", "selectionText",
];
const themeSections = ["colors", "images", "properties"];
const owned = new Map();
let desired = null;
let pending = false;
let updating = false;
let nativePort = null;

function browserTheme(palette) {
  if (!palette || !["light", "dark"].includes(palette.scheme) ||
      !colorRoles.every(role => typeof palette[role] === "string" &&
        palette[role].length === 7 && /^#[0-9a-f]{6}$/i.test(palette[role]))) {
    return null;
  }
  return {
    colors: {
      frame: palette.background,
      tab_background_text: palette.foreground,
      tab_selected: palette.toolbar,
      tab_text: palette.foreground,
      tab_line: palette.accent,
      toolbar: palette.toolbar,
      toolbar_text: palette.foreground,
      toolbar_bottom_separator: palette.border,
      toolbar_field: palette.field,
      toolbar_field_text: palette.foreground,
      toolbar_field_border: palette.border,
      toolbar_field_border_focus: palette.accent,
      toolbar_field_highlight: palette.selection,
      toolbar_field_highlight_text: palette.selectionText,
      popup: palette.toolbar,
      popup_text: palette.foreground,
      popup_border: palette.border,
      popup_highlight: palette.selection,
      popup_highlight_text: palette.selectionText,
      icons_attention: palette.accent,
      tab_loading: palette.accent,
      sidebar: palette.background,
      sidebar_text: palette.foreground,
      sidebar_border: palette.border,
      sidebar_highlight: palette.selection,
      sidebar_highlight_text: palette.selectionText,
    },
    properties: {
      color_scheme: palette.scheme,
      content_color_scheme: "system",
    },
  };
}

function sameTheme(first, second) {
  return themeSections.every(section => {
    const left = first?.[section] ?? {};
    const right = second?.[section] ?? {};
    const keys = new Set([...Object.keys(left), ...Object.keys(right)]);
    // Firefox's schema can return omitted color and property slots as null.
    return [...keys].every(key => (left[key] ?? null) === (right[key] ?? null));
  });
}

async function usesSystemTheme() {
  try {
    // The Theme API does not identify the selected add-on. An empty custom
    // theme and Firefox's System theme can return the same theme object.
    return (await browser.management.get(SYSTEM_THEME)).enabled;
  } catch {
    return false;
  }
}

async function updateWindows() {
  const next = desired;
  const follow = next && await usesSystemTheme();
  const windows = await browser.windows.getAll({windowTypes: ["normal"]});
  for (const {id} of windows) {
    try {
      const current = await browser.theme.getCurrent(id);
      if (pending) {
        return;
      }
      const ours = owned.has(id) && sameTheme(current, owned.get(id));
      if (!follow) {
        owned.delete(id);
        if (ours) {
          await browser.theme.reset(id);
        }
      } else if (ours || sameTheme(current, null)) {
        if (!sameTheme(current, next)) {
          owned.set(id, next);
          await browser.theme.update(id, next);
        }
      } else {
        owned.delete(id);
      }
    } catch (error) {
      // A window can close while its Theme API request is in flight.
      owned.delete(id);
      console.debug("Folio Everywhere could not update a window", error);
    }
  }
}

async function refresh() {
  pending = true;
  if (updating) {
    return;
  }
  updating = true;
  try {
    while (pending) {
      pending = false;
      await updateWindows();
    }
  } catch (error) {
    console.debug("Folio Everywhere could not read browser windows", error);
  } finally {
    updating = false;
  }
}

browser.theme.onUpdated.addListener(({theme, windowId}) => {
  if (owned.has(windowId) && sameTheme(theme, owned.get(windowId))) {
    return;
  }
  if (windowId === undefined) {
    // Firefox drops every per-window override on a global theme change.
    owned.clear();
  } else {
    owned.delete(windowId);
  }
  void refresh();
});
browser.management.onEnabled.addListener(({type}) => {
  if (type === "theme") {
    void refresh();
  }
});
browser.windows.onCreated.addListener(() => void refresh());
browser.windows.onRemoved.addListener(id => owned.delete(id));

function connectHost() {
  if (nativePort) {
    return;
  }
  try {
    const port = browser.runtime.connectNative(HOST);
    nativePort = port;
    port.onMessage.addListener(message => {
      desired = browserTheme(message?.browser);
      void refresh();
    });
    port.onDisconnect.addListener(() => {
      nativePort = null;
      desired = null;
      void refresh();
      if (port.error) {
        console.debug("Folio Everywhere lost its session connection", port.error);
      }
    });
  } catch (error) {
    console.debug("Folio Everywhere could not connect to the session", error);
  }
}

browser.runtime.onStartup.addListener(connectHost);
connectHost();
