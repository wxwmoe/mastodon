import { expect, it } from 'vitest';

import { restorePrerenderedStyles } from '../wxw_rich_text_styles';

it.each([
  'status__content',
  'admin-account-bio__content',
  'account-card__bio',
  'poll__option__text',
])('restores allowed styles in .%s and consumes the marker', (className) => {
  const root = document.createElement('div');
  root.innerHTML = `<div class="${className}"><p><b data-wxw-style="color: red; padding: 4px; position: relative">text</b></p></div>`;

  restorePrerenderedStyles(root);

  const text = root.querySelector('b')!;
  expect(text.style.color).toBe('red');
  expect(text.style.paddingTop).toBe('4px');
  expect(text.style.position).toBe('');
  expect(text.hasAttribute('data-wxw-style')).toBe(false);
  expect(root.textContent).toBe('text');
});

it('restores the value of an admin profile field', () => {
  const root = document.createElement('div');
  root.innerHTML = '<dl class="admin-account-bio__fields"><dt>Colour</dt><dd><span data-wxw-style="color: red">Red</span></dd></dl>';

  restorePrerenderedStyles(root);

  const value = root.querySelector('span')!;
  expect(value.style.color).toBe('red');
  expect(value.hasAttribute('data-wxw-style')).toBe(false);
});

it('leaves other content and unmarked text alone', () => {
  const root = document.createElement('div');
  root.innerHTML = '<p data-wxw-style="color: green">outside</p><div class="status__content"><p>plain</p></div>';

  restorePrerenderedStyles(root);

  const [outside, plain] = root.querySelectorAll('p');
  expect(outside?.hasAttribute('style')).toBe(false);
  expect(outside?.getAttribute('data-wxw-style')).toBe('color: green');
  expect(plain?.outerHTML).toBe('<p>plain</p>');
});
