import { IDBFactory } from 'fake-indexeddb';

import { customEmojiFactory } from '@/testing/factories';

import { loadAllCustomEmoji, putCustomEmojiData, testClear } from '../database';

afterEach(() => {
  testClear();
  indexedDB = new IDBFactory();
});

it('restores directory order from IndexedDB and replaces it when the collection changes', async () => {
  const emojis = ['zebra', '12', '2', 'apple'].map(shortcode => customEmojiFactory({ shortcode }));
  await putCustomEmojiData({ emojis, clear: true, etag: 'first' });
  const cached = await loadAllCustomEmoji(null);
  expect(cached?.emojis.map(({ shortcode }) => shortcode)).toEqual(['zebra', '12', '2', 'apple']);
  await expect(loadAllCustomEmoji('first')).resolves.toBeNull();

  await putCustomEmojiData({ emojis: emojis.slice(1).reverse(), clear: true, etag: 'second' });
  const reordered = await loadAllCustomEmoji('first');
  expect(reordered?.etag).toBe('second');
  expect(reordered?.emojis.map(({ shortcode }) => shortcode)).toEqual(['apple', '2', '12']);
});
