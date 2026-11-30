import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';

import { AnimateEmojiProvider } from '@/mastodon/components/emoji/context';

import { ReactionImage } from '../wxw_reaction_image';

const settings = vi.hoisted(() => ({ autoPlayGif: false }));
vi.mock('@/mastodon/initial_state', async original => ({
  ...await original<typeof import('@/mastodon/initial_state')>(),
  get autoPlayGif() { return settings.autoPlayGif; },
}));
vi.mock('@/mastodon/components/emoji', () => ({ Emoji: ({ code }: { code: string }) => <>{code}</> }));
afterEach(() => {
  cleanup();
  settings.autoPlayGif = false;
});

it('selects the animated original for a remote reaction and a queued picker item with autoplay on', () => {
  settings.autoPlayGif = true;
  const row = { name: 'cat@peer.test', url: '/cat.gif', static_url: '/cat.png' };
  const { rerender } = render(<ReactionImage row={row} />);
  const img = () => screen.getByRole('img', { name: ':cat@peer.test:' });
  expect(img().getAttribute('src')).toBe('/cat.gif');
  fireEvent.mouseLeave(img());
  expect(img().getAttribute('src')).toBe('/cat.gif');
  rerender(<ReactionImage row={row} picker />);
  expect(img().dataset.src).toBe('/cat.gif');
});

it('uses the surrounding Mastodon hover area for announcement reactions', () => {
  render(<AnimateEmojiProvider data-testid='announcement'>
    <ReactionImage row={{ name: 'cat', url: '/a.gif', static_url: '/a.png' }} />
  </AnimateEmojiProvider>);
  const img = screen.getByRole('img');
  fireEvent.mouseEnter(screen.getByTestId('announcement'));
  expect(img.getAttribute('src')).toBe('/a.gif');
  fireEvent.mouseLeave(screen.getByTestId('announcement'));
  expect(img.getAttribute('src')).toBe('/a.png');
});

it('renders announcement artwork with an empty picker catalog and animates on hover', () => {
  render(<ReactionImage row={{ name: 'cat', url: '/a.gif', static_url: '/a.png' }} />);
  const img = screen.getByRole('img', { name: ':cat:' });
  expect(img.getAttribute('src')).toBe('/a.png');
  fireEvent.mouseEnter(img);
  expect(img.getAttribute('src')).toBe('/a.gif');
  fireEvent.mouseLeave(img);
  expect(img.getAttribute('src')).toBe('/a.png');
});

it('passes native emoji and missing custom artwork to the standard emoji renderer', () => {
  const { rerender } = render(<ReactionImage row={{ name: '❤️' }} />);
  expect(screen.getByText('❤️')).toBeTruthy();
  rerender(<ReactionImage row={{ name: 'cat@peer.example' }} />);
  expect(screen.getByText(':cat@peer.example:')).toBeTruthy();
});

it('leaves decorative missing artwork blank and displays a replacement URL when it arrives', () => {
  const name = 'very_long_shortcode@peer.example';
  const { container, rerender } = render(<ReactionImage row={{ name }} decorative />);
  const placeholder = () => container.querySelector('.wxw-reaction-image-placeholder[aria-hidden="true"]');
  expect(placeholder()).not.toBeNull();
  expect(container.textContent).toBe('');

  rerender(<ReactionImage row={{ name, static_url: '/missing.png' }} decorative />);
  const image = container.querySelector('img')!;
  expect(image.alt).toBe('');
  fireEvent.error(image);
  expect(placeholder()).not.toBeNull();
  expect(container.textContent).toBe('');

  rerender(<ReactionImage row={{ name, static_url: '/working.png' }} decorative />);
  expect(container.querySelector('img')?.getAttribute('src')).toBe('/working.png');
  expect(placeholder()).toBeNull();
  rerender(<ReactionImage row={{ name: '🎉' }} decorative />);
  expect(container.textContent).toBe('🎉');
});
