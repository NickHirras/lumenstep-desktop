// SPDX-License-Identifier: GPL-2.0-or-later
// A made-up Electron app for desktop/electron-menu-test. Like many real ones it draws its own
// title bar, hides its menu bar and gives every window the application menu.
const {app, BrowserWindow, Menu, ipcMain} = require('electron');
const fs = require('fs');

const scene = process.env.SCENE;
const say = (what, window) => fs.appendFileSync('/out/app.log', `${what} · ${window ? window.getTitle() : 'no window'}\n`);

function menu(extra) {
  return Menu.buildFromTemplate([
    {label: '&File', submenu: [
      {label: 'New Chat', accelerator: 'Ctrl+N', click: (item, window) => say('New Chat', window)},
      {label: 'Unavailable', enabled: false},
      {label: 'Send', accelerator: 'Ctrl+Return'},
      {label: 'Forget', accelerator: 'Shift+Delete'},
      {type: 'separator'},
      {role: 'close'}]},
    {role: 'editMenu'},
    {label: 'View', submenu: [
      {label: 'Sidebar', type: 'checkbox', checked: true, click: (item, window) => say(`Sidebar ${item.checked}`, window)},
      {label: 'Zoom', submenu: [
        {label: 'Bigger', accelerator: 'Ctrl+=', click: (item, window) => say('Bigger', window)}]},
      {role: 'togglefullscreen'}]},
    ...(extra ? [{label: extra, submenu: [{label: 'Only Here', click: (item, window) => say('Only Here', window)}]}] : []),
  ]);
}

function open(title, options = {}) {
  const window = new BrowserWindow({width: 700, height: 420, title, autoHideMenuBar: true, ...options});
  window.on('page-title-updated', event => event.preventDefault());
  const page = `<body style="font:20px sans-serif;background:#dde6f5"><h3>${title}</h3><textarea autofocus rows=4 cols=40>Words of ${title}</textarea>`;
  window.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(page));
  window.webContents.on('did-finish-load', () => window.webContents.focus());
  return window;
}

app.whenReady().then(() => {
  Menu.setApplicationMenu(menu());
  const hidden = {titleBarStyle: 'hidden', titleBarOverlay: {height: 40}};
  if (scene === 'framed') open('Framed');
  else open('First', hidden);
  if (scene === 'same' || scene === 'different') {
    setTimeout(() => {
      const second = open('Second', hidden);
      if (scene === 'different') second.setMenu(menu('Extras'));
      say('opened', second);
    }, 2500);
  }
});
