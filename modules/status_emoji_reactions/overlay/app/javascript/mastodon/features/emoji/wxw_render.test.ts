import { unicodeEmojiFactory } from '@/testing/factories';

import { EMOJI_MODE_NATIVE, EMOJI_MODE_TWEMOJI } from './constants';
import { shouldRenderImage } from './render';

test('chooses artwork by its packaged filename for equivalent Unicode spellings', () => {
  const data = { ...unicodeEmojiFactory(), hexcode: '1F44D', unicode: '👍\uFE0F' };
  const state = { type: 'unicode', code: '1F44D', data } as const;
  expect(shouldRenderImage(state, EMOJI_MODE_TWEMOJI)).toBe(true);
  expect(shouldRenderImage(state, EMOJI_MODE_NATIVE)).toBe(false);
  expect(shouldRenderImage({ ...state, data: { ...data, hexcode: '10FFFF' } }, EMOJI_MODE_TWEMOJI)).toBe(false);
});
