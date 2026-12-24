"use strict";

const HOST = "dev.palette.theme";
const RECONNECT_MS = 1000;

let port = null;
let reconnectTimer = null;

function scheduleReconnect() {
  if (reconnectTimer !== null) {
    return;
  }
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connect();
  }, RECONNECT_MS);
}

function connect() {
  if (port !== null) {
    return;
  }

  let current;
  try {
    current = browser.runtime.connectNative(HOST);
  } catch (error) {
    console.warn("Palette Theme: native host connection failed", error);
    scheduleReconnect();
    return;
  }
  port = current;

  current.onMessage.addListener((theme) => {
    if (theme === null || typeof theme !== "object" || Array.isArray(theme)) {
      console.error("Palette Theme: ignoring invalid theme", theme);
      return;
    }
    browser.theme.update(theme).catch((error) => {
      console.error("Palette Theme: theme update rejected", error);
    });
  });

  current.onDisconnect.addListener((disconnected) => {
    if (disconnected.error) {
      console.warn("Palette Theme: native host disconnected", disconnected.error.message);
    }
    if (port === current) {
      port = null;
    }
    scheduleReconnect();
  });

  try {
    current.postMessage({ type: "getTheme" });
  } catch (error) {
    console.warn("Palette Theme: could not request theme", error);
    current.disconnect();
  }
}

connect();
