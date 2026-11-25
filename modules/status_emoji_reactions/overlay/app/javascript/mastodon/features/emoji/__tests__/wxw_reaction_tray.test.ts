import { afterEach, expect, it, vi } from 'vitest';

import { cachedReactionTray, expireReactionTray, loadReactionTray } from '../wxw_reaction_tray';

const test = vi.hoisted(() => ({ token: 'a', get: vi.fn() }));
vi.mock('@/mastodon/api', () => ({ default: () => ({ get: test.get }) }));
vi.mock('@/mastodon/initial_state', () => ({ getAccessToken: () => test.token }));

afterEach(() => {
  test.token += 'x';
  test.get.mockReset();
  vi.useRealTimers();
});

it('shares in-flight loads and reopens an empty or populated tray without a request', async () => {
  vi.useFakeTimers();
  test.get.mockResolvedValue({ data: [], headers: { etag: 'first' } });
  const first = loadReactionTray();
  expect(loadReactionTray()).toBe(first);
  const rows = await first;
  expect(await loadReactionTray()).toBe(rows);
  expect(test.get).toHaveBeenCalledTimes(1);
  vi.advanceTimersByTime(5 * 60_000);
  expect(await loadReactionTray()).toBe(rows);
  expect(test.get).toHaveBeenCalledTimes(2);
  window.dispatchEvent(new Event('blur'));
  test.get.mockResolvedValue({ data: [{ name: '🍮' }], headers: { etag: 'second' } });
  expect(await loadReactionTray()).toEqual([{ name: '🍮' }]);
  expect(await loadReactionTray()).toBe(cachedReactionTray());
  expect(test.get).toHaveBeenCalledTimes(3);
});

it('isolates sessions and ignores a superseded response even if it finishes last', async () => {
  let finish!: (value: unknown) => void;
  test.get.mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }));
  const old = loadReactionTray();
  expireReactionTray();
  test.get.mockResolvedValueOnce({ data: [{ name: '🍮' }], headers: { etag: 'new' } });
  const current = await loadReactionTray();
  finish({ data: [{ name: '👍' }], headers: { etag: 'old' } });
  await old;
  expect(cachedReactionTray()).toBe(current);
  test.token += 'b';
  expect(cachedReactionTray()).toBeUndefined();
  test.get.mockRejectedValueOnce(new Error('offline'));
  await expect(loadReactionTray()).rejects.toThrow('offline');
  test.get.mockResolvedValueOnce({ data: [], headers: { etag: 'other' } });
  expect(await loadReactionTray()).toEqual([]);
});
