import { isAxiosError } from 'axios';

import api from '@/mastodon/api';
import type { WxwReactionEmoji } from '@/mastodon/api_types/wxw_reaction';
import { getAccessToken } from '@/mastodon/initial_state';
import { MINUTE } from '@/mastodon/utils/time';

interface Tray {
  token?: string;
  rows?: WxwReactionEmoji[];
  etag?: string;
  freshUntil?: number;
  request?: Promise<WxwReactionEmoji[]>;
}

let tray: Tray = {};

function currentTray() {
  const token = getAccessToken();
  if (tray.token !== token) tray = { token };
  return tray;
}

export function expireReactionTray() {
  // Detach an in-flight response so it cannot make the old snapshot fresh again.
  tray = { token: tray.token, rows: tray.rows, etag: tray.etag };
}

window.addEventListener('pagehide', expireReactionTray);
window.addEventListener('blur', expireReactionTray);

export function cachedReactionTray() {
  return currentTray().rows;
}

export function loadReactionTray() {
  const entry = currentTray();
  if (entry.rows && Date.now() < (entry.freshUntil ?? 0)) return Promise.resolve(entry.rows);

  entry.request ??= api().get<WxwReactionEmoji[]>('/api/v1/wxw/emoji/reactions')
    .then(({ data, headers }) => {
      const etag = headers.etag as string | undefined;
      if (!etag || etag !== entry.etag || !entry.rows) entry.rows = data;
      entry.etag = etag;
      entry.freshUntil = Date.now() + 5 * MINUTE;
      return entry.rows;
    })
    .catch((error: unknown) => {
      if (isAxiosError(error) && (error.response?.status === 401 || error.response?.status === 403)) {
        entry.rows = undefined;
        entry.etag = undefined;
        entry.freshUntil = undefined;
      }
      throw error;
    })
    .finally(() => { entry.request = undefined; });
  return entry.request;
}
