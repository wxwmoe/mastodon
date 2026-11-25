// @vitest-environment node
import { afterEach, expect, it, vi } from 'vitest';

import { revalidateReactionTray } from './wxw_reaction_tray';

afterEach(() => vi.unstubAllGlobals());

it('reuses a private response only after the origin validates that session', async () => {
  const entries = new Map<string, Response>();
  const cache = {
    match: async (key: URL) => entries.get(key.href)?.clone(),
    put: async (key: URL, data: Response) => entries.set(key.href, data),
    delete: async (key: URL) => entries.delete(key.href),
  };
  vi.stubGlobal('caches', { open: async () => cache });
  const network = vi.fn<typeof fetch>();
  vi.stubGlobal('fetch', network);
  const request = (bearer: string) => new Request('https://example.test/api/v1/wxw/emoji/reactions', {
    headers: { Authorization: 'Bearer ' + bearer },
  });
  const a = request('session-a');
  const b = request('session-b');

  network.mockResolvedValueOnce(Response.json(['👍'], { headers: { ETag: '"one"' } }));
  await revalidateReactionTray(a);
  network.mockResolvedValueOnce(new Response(null, { status: 304 }));
  expect(await (await revalidateReactionTray(a)).json()).toEqual(['👍']);
  expect(new Headers(network.mock.lastCall?.[1]?.headers).get('If-None-Match')).toBe('"one"');

  network.mockResolvedValueOnce(Response.json(['🍮'], { headers: { ETag: '"two"' } }));
  await revalidateReactionTray(b);
  expect(new Headers(network.mock.lastCall?.[1]?.headers).has('If-None-Match')).toBe(false);
  expect(entries.size).toBe(2);
  for (const key of entries.keys()) expect(key).toMatch(/\?session=[0-9a-f]{64}$/);

  network.mockResolvedValueOnce(new Response(null, { status: 401 }));
  expect((await revalidateReactionTray(a)).status).toBe(401);
  expect(entries.size).toBe(1);
  network.mockRejectedValueOnce(new TypeError('offline'));
  await expect(revalidateReactionTray(b)).rejects.toThrow('offline');
  network.mockResolvedValueOnce(Response.json([], { headers: { ETag: '"two"', 'Cache-Control': 'no-store' } }));
  await revalidateReactionTray(b);
  expect(entries.size).toBe(0);
});
