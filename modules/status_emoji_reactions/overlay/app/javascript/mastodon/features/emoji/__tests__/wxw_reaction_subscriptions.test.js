import { afterEach, expect, it, vi } from 'vitest';

import { createReactionSubscriptions, maxReactionSubscriptions } from '../wxw_reaction_subscriptions';

afterEach(() => vi.useRealTimers());

it('keeps both restored pages in server FIFO order across frames of 20 even with partially retained pages', () => {
  const server = new Set();
  const frames = [];
  const client = createReactionSubscriptions(data => {
    const frame = JSON.parse(data);
    expect(frame.type).toBe('subscribe');
    frames.push(frame.statuses);
    for (const id of frame.statuses) {
      if (server.has(id)) continue;
      if (server.size === maxReactionSubscriptions) server.delete(server.values().next().value);
      server.add(id);
    }
  });
  for (let i = 16; i < 16 + maxReactionSubscriptions; i++) client.subscribe(String(i));
  client.flush();
  const pages = Array.from({ length: 40 }, (_, i) => String(i + 1));
  for (const id of pages) client.subscribe(id);
  client.protectPage(pages, true);
  client.flush();
  expect(frames.slice(1)).toEqual([pages.slice(0, 20), pages.slice(20)]);
  for (let i = 1; i < 16 + maxReactionSubscriptions; i++) expect(client.hasSent(String(i))).toBe(server.has(String(i)));
  expect(pages.every(id => server.has(id))).toBe(true);
  client.reset();
});

it('uses the same arrays for one or many posts and frees the old timeline before subscribing', () => {
  vi.useFakeTimers();
  const frames = [];
  const batch = createReactionSubscriptions(data => frames.push(JSON.parse(data)));
  const limit = maxReactionSubscriptions;
  const original = Array.from({ length: limit }, (_, i) => String(i + 1));
  original.forEach(id => batch.subscribe(id));
  vi.advanceTimersByTime(100);
  const frame = (type, ids) => ({ type, stream: 'wxw:reactions', statuses: ids });
  expect(frames).toEqual([frame('subscribe', original)]);

  batch.subscribe('2000');
  batch.flush();
  expect(frames.slice(1)).toEqual([frame('subscribe', ['2000'])]);
  const visible = [...original.slice(1), '2000'];
  visible.forEach(id => batch.unsubscribe(id));
  const replacement = original.map(id => String(Number(id) + 4000));
  replacement.forEach(id => batch.subscribe(id));
  batch.flush();
  expect(frames.slice(2)).toEqual([{ type: 'unsubscribe', stream: 'wxw:reactions' }, frame('subscribe', replacement)]);
  batch.unsubscribe(replacement[0]);
  batch.subscribe(replacement[0]);
  batch.subscribe('8000');
  batch.unsubscribe('8000');
  batch.flush();
  expect(frames).toHaveLength(4);
  batch.unsubscribe(replacement[0]);
  batch.flush();
  expect(frames.at(-1)).toEqual(frame('unsubscribe', [replacement[0]]));
});

it('keeps a normal page in one frame when it coincides with recovery', () => {
  const frames = [];
  const client = createReactionSubscriptions(data => frames.push(JSON.parse(data).statuses));
  const loaded = Array.from({ length: 150 }, (_, i) => String(i + 1));
  const restored = Array.from({ length: 40 }, (_, i) => String(i + 200));
  for (const id of [...loaded, ...restored]) client.subscribe(id);
  client.protectPage(restored, true);
  client.flush();
  expect(frames).toEqual([loaded, restored.slice(0, 20), restored.slice(20)]);
});

it('mirrors capacity eviction without unsubscribe frames during page or live bursts', () => {
  vi.useFakeTimers();
  const limit = maxReactionSubscriptions, frames = [], evicted = [];
  const batch = createReactionSubscriptions(data => frames.push(JSON.parse(data)), id => evicted.push(id));
  for (let i = 1; i <= limit + 3; i++) batch.subscribe(String(i));
  batch.flush();
  expect(frames[0].statuses).toHaveLength(limit);
  expect(evicted).toEqual(['1', '2', '3']);
  const next = String(limit + 4);
  batch.subscribe(next);
  batch.subscribe('4');
  vi.advanceTimersByTime(100);
  batch.subscribe('4');
  vi.advanceTimersByTime(100);
  expect(frames.slice(1).map(frame => [frame.type, frame.statuses])).toEqual([['subscribe', [next]], ['subscribe', ['4']]]);
  expect(evicted.slice(3)).toEqual(['4', '5']);
});

it('keeps visible neighbours subscribed when restoring a post at the FIFO boundary', () => {
  const limit = maxReactionSubscriptions;
  const visible = new Set();
  const server = new Set();
  const frames = [];
  const batch = createReactionSubscriptions(data => {
    const frame = JSON.parse(data);
    expect(frame.type).toBe('subscribe');
    expect(frame.statuses.length).toBeLessThanOrEqual(limit);
    frames.push(frame.statuses);
    for (const id of frame.statuses) {
      if (server.has(id)) continue;
      if (server.size === limit) server.delete(server.values().next().value);
      server.add(id);
    }
  }, undefined, () => visible);
  for (let i = 2; i <= limit + 1; i++) batch.subscribe(String(i));
  batch.flush();
  for (const id of ['1', '2', '3']) visible.add(id);
  batch.subscribe('1');
  batch.flush();
  expect(frames[1]).toEqual(['1', '2', '3']);
  expect(server.has('4')).toBe(false);
  for (let i = 1; i <= limit + 1; i++) expect(batch.hasSent(String(i))).toBe(server.has(String(i)));
  for (let i = limit + 2; i < limit * 2 + 2; i++) batch.subscribe(String(i));
  batch.flush();
  expect(frames).toHaveLength(3);
  for (const id of visible) {
    expect(server.has(id)).toBe(true);
    expect(batch.hasSent(id)).toBe(true);
  }
});
