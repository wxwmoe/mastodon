import { createRef } from 'react';

import { act, fireEvent, render } from '@testing-library/react';
import { expect, it, vi } from 'vitest';

import PickerCategory from '../wxw_picker_category';

vi.mock('emoji-mart/dist-es/components/emoji/nimble-emoji', () => ({
  default: ({ emoji }) => <button type='button'><img alt={emoji} data-src={emoji} /></button>,
}));

it('mounts only the heading when folded and releases image observers for discarded rows', () => {
  const ref = createRef();
  const emojis = Array.from({ length: 5000 }, (_, i) => `cat_${i}`);
  const watched = new Set();
  const images = { watch(image) { watched.add(image); return () => watched.delete(image); } };
  const menu = render(<div><PickerCategory ref={ref} id='custom-Cats' name='Cats' i18n={{ categories: {} }}
    emojis={emojis} images={images} initiallyExpanded={false} onLayout={() => {}}
    grid={{ columns: 5, width: 20, height: 20 }} native={false} perLine={5} emojiProps={{}} hasStickyPosition /></div>);
  const toggle = menu.getByRole('button', { name: 'Cats' });
  expect(menu.queryByRole('list')).toBeNull();
  expect(watched.size).toBe(0);

  fireEvent.click(toggle);
  const list = menu.getByRole('list');
  expect(list.style.height).toBe('20000px');
  list.getBoundingClientRect = () => ({ top: 0, bottom: 20000 });
  act(() => ref.current.updateWindow({ top: 0, bottom: 100, height: 100 }));
  expect(watched.size).toBe(50);
  const focused = menu.getByAltText('cat_0').parentElement;
  act(() => focused.focus());
  act(() => ref.current.updateWindow({ top: 9900, bottom: 10000, height: 100 }));
  expect(document.activeElement).toBe(focused);
  expect(menu.queryByAltText('cat_1')).toBeNull();
  expect(menu.getByAltText('cat_2499')).toBeTruthy();
  expect(watched.size).toBe(76);

  act(() => ref.current.updateDisplay('none'));
  expect(watched.size).toBe(0);
  act(() => ref.current.updateDisplay('inherit'));
  act(() => ref.current.updateWindow({ top: 0, bottom: 100, height: 100 }));
  expect(watched.size).toBe(50);

  fireEvent.click(toggle);
  expect(menu.queryByRole('list')).toBeNull();
  expect(watched.size).toBe(0);
});
