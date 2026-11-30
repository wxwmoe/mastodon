import type { ComponentProps, MouseEventHandler } from 'react';

import { IntlProvider } from 'react-intl';

import { Provider } from 'react-redux';
import { MemoryRouter } from 'react-router-dom';

import { configureStore } from '@reduxjs/toolkit';
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { fromJS } from 'immutable';
import { afterAll, afterEach, beforeAll, beforeEach, expect, it, vi } from 'vitest';

import type { openModal } from '@/mastodon/actions/modal';
import { AccountBio } from '@/mastodon/components/account_bio';
import { EmojiHTML } from '@/mastodon/components/emoji/html';
import { StatusContent } from '@/mastodon/components/status/content';
import { useElementHandledLink } from '@/mastodon/components/status/handled_link';
import { RichText } from '@/mastodon/components/wxw_rich_text';
import * as emojiDatabase from '@/mastodon/features/emoji/database';
import { ConfirmationModal } from '@/mastodon/features/ui/components/confirmation_modals/confirmation_modal';

const dispatch = vi.hoisted(() => vi.fn<(action: ReturnType<typeof openModal>) => void>());
vi.mock('mastodon/store', async () => ({
  ...(await import('mastodon/store/typed_functions')),
  useAppDispatch: () => dispatch,
}));

beforeEach(() => {
  render(<div className='modal-root' />);
});

afterEach(() => {
  cleanup();
  dispatch.mockClear();
  vi.restoreAllMocks();
});

// jsdom omits innerText. Mastodon reads it on detached template elements.
beforeAll(() => {
  Object.defineProperty(HTMLElement.prototype, 'innerText', {
    configurable: true,
    get(this: HTMLElement) {
      return this.textContent;
    },
  });
});
afterAll(() => {
  Reflect.deleteProperty(HTMLElement.prototype, 'innerText');
});

const target = 'https://example.org/story?one=1&two=2#section';

function Body({ html, handled, onClick }: {
  html: string;
  handled: boolean;
  onClick?: MouseEventHandler<HTMLDivElement>;
}) {
  const { onElement } = useElementHandledLink({
    hrefToMention: (href) => href === 'https://remote.example/@alice'
      ? { id: '7', username: 'alice', acct: 'alice@remote.example', url: href }
      : undefined,
    hrefToCollectionId: (href) => href === 'https://remote.example/list' ? '42' : undefined,
  });
  return <RichText htmlString={html} onElement={handled ? onElement : undefined} onClick={onClick} />;
}

function mount(html: string, handled = true, onClick?: MouseEventHandler<HTMLDivElement>) {
  render(
    <IntlProvider locale='en'>
      <MemoryRouter><Body html={html} handled={handled} onClick={onClick} /></MemoryRouter>
    </IntlProvider>,
  );
  return screen.getByRole<HTMLAnchorElement>('link');
}

function showConfirmation() {
  expect(dispatch).toHaveBeenCalledTimes(1);
  const action = dispatch.mock.calls[0]![0];
  expect(action.payload.modalType).toBe('CONFIRM');
  const props = action.payload.modalProps as Omit<ComponentProps<typeof ConfirmationModal>, 'onClose'>;
  const close = vi.fn();
  render(
    <IntlProvider locale='en'>
      <MemoryRouter><ConfirmationModal {...props} onClose={close} /></MemoryRouter>
    </IntlProvider>,
  );
  return close;
}

it.each(['status', 'bio'])('opens the confirmation from the actual %s component', (surface) => {
  const html = '<p><a href="' + target + '">Read</a></p>';
  const data = {
    accounts: new Map([['7', { note_emojified: html }]]),
    statuses: fromJS({ post: { contentHtml: html, mentions: [], tagged_collections: [] } }),
    server: { translationLanguages: {} },
  };
  const store = configureStore({ reducer: () => data });
  render(
    <Provider store={store}>
      <IntlProvider locale='en'>
        <MemoryRouter>
          {surface === 'status' ? <StatusContent statusId='post' /> : <AccountBio accountId='7' />}
        </MemoryRouter>
      </IntlProvider>
    </Provider>,
  );
  const link = screen.getByRole<HTMLAnchorElement>('link');
  expect(link.href).toBe(target);
  expect(fireEvent.click(link)).toBe(false);
  showConfirmation();
  expect(screen.getByText(target)).toBeTruthy();
});

it.each([true, false])('confirms a named link while preserving its original href (handled: %s)', (handled) => {
  const open = vi.spyOn(window, 'open').mockReturnValue(null);
  const link = mount('<a href="' + target + '"><strong>Read the story</strong></a>', handled);
  expect(link.getAttribute('href')).toBe(target);
  expect(fireEvent.click(screen.getByText('Read the story'))).toBe(false);
  showConfirmation();
  expect(screen.getByText('example.org')).toBeTruthy();
  expect(screen.getByText(target)).toBeTruthy();
  expect(open).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { name: 'Continue to website' }));
  expect(open).toHaveBeenCalledWith(target, link.target || '_self', 'noopener,noreferrer');
});

it('cancels without opening or changing the destination', () => {
  const open = vi.spyOn(window, 'open').mockReturnValue(null);
  const link = mount('<a href="' + target + '">Read</a>');
  fireEvent.click(link);
  const close = showConfirmation();
  fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));
  expect(close).toHaveBeenCalledExactlyOnceWith();
  expect(open).not.toHaveBeenCalled();
  expect(link.href).toBe(target);
});

it('allows keyboard activation to follow an external link in a standalone embed', () => {
  document.querySelector('.modal-root')?.classList.remove('modal-root');
  const link = mount('<a target="_blank" href="' + target + '">Read</a>', false);
  link.focus();
  expect(document.activeElement).toBe(link);
  expect(fireEvent.click(link, { detail: 0 })).toBe(true);
  expect(link.href).toBe(target);
  expect(dispatch).not.toHaveBeenCalled();
});

it.each([
  '<img class="emojione" alt="🐈">',
  '<span class="emojione emoji-loading" title="🐈"></span>',
])('recognizes a visible emoji URL while rendering %s', (emoji) => {
  const link = mount('<a href="https://example.org/🐈">Read</a>');
  link.innerHTML = '<span class="invisible">https://</span>example.org/' + emoji;
  expect(fireEvent.click(link)).toBe(true);
  link.href = 'https://example.org/🐕';
  expect(fireEvent.click(link)).toBe(false);
  expect(dispatch).toHaveBeenCalledOnce();
});

it.each(['native', 'twemoji'])('retains the literal URL when the %s emoji artwork has a variation selector', async (style) => {
  vi.spyOn(emojiDatabase, 'loadLegacyShortcodesByShortcode').mockResolvedValue(undefined);
  vi.spyOn(emojiDatabase, 'loadEmojiByHexcode').mockResolvedValue({
    hexcode: '1F408', unicode: '🐈\uFE0F', label: 'cat', shortcodes: [], tokens: [],
  });
  const meta = fromJS({ locale: 'en', emoji_style: style });
  const store = configureStore({ reducer: () => ({ meta }) });
  const url = 'https://example.org/🐈';
  render(<Provider store={store}><IntlProvider locale='en'><MemoryRouter>
    <Body html={'<p>🐈</p><a href="' + url + '">' + url + '</a>'} handled={false} />
  </MemoryRouter></IntlProvider></Provider>);
  const link = screen.getByRole<HTMLAnchorElement>('link');
  await waitFor(() => {
    const paragraph = screen.getByRole('paragraph');
    if (style === 'twemoji') {
      expect(link.querySelector('img')?.getAttribute('alt')).toBe('🐈');
      expect(paragraph.querySelector('img')?.getAttribute('alt')).toBe('🐈\uFE0F');
    } else {
      expect(link.textContent).toBe(url);
      expect(paragraph.textContent).toBe('🐈\uFE0F');
    }
  });
  expect(fireEvent.click(link)).toBe(true);
  link.href = url + '\uFE0F';
  expect(fireEvent.click(link)).toBe(false);
});

it.each([
  ['https://example.org', 'https://example.org/'],
  ['EXAMPLE.org/story', 'https://example.org/story'],
  ['//example.org/story', 'https://example.org/story'],
  ['<b>https://example.org</b>/story', 'https://example.org/story'],
  ['<span class="invisible">https://</span>www.example.org', 'https://www.example.org/'],
  ['<span class="invisible">https://www.</span><span>example.org/story</span><span class="invisible"></span>', 'https://www.example.org/story'],
  ['<span class="invisible">https://www.</span><span class="ellipsis">example.org/abcdefghijklmnopqr</span><span class="invisible">stuvwxyz</span>', 'https://www.example.org/abcdefghijklmnopqrstuvwxyz'],
])('opens a visible or Mastodon-shortened URL directly: %s', (label, href) => {
  const link = mount('<a href="' + href + '">' + label + '</a>');
  expect(link.href).toBe(href);
  expect(fireEvent.click(link)).toBe(true);
  expect(dispatch).not.toHaveBeenCalled();
});

it.each([
  'https://different.example/story',
  'https://example.org/elsewhere',
  '<img alt=":cat:">',
  '<span class="invisible">https://example.org</span>/story',
])('confirms a destination obscured by %s', (label) => {
  const link = mount('<a href="https://example.org/story">' + label + '</a>');
  expect(fireEvent.click(link)).toBe(false);
  expect(dispatch).toHaveBeenCalledOnce();
});

it.each([
  ['/about', 'About', '/about'],
  [window.location.origin + '/about', 'About', '/about'],
  ['https://remote.example/tags/cat', '#cat', '/tags/cat'],
  ['https://remote.example/@alice', '@alice', '/@alice@remote.example'],
  ['https://remote.example/list', 'Our collection', '/collections/42'],
])('keeps Mastodon navigation for %s', (href, label, path) => {
  const link = mount('<a href="' + href + '">' + label + '</a>');
  expect(new URL(link.href).pathname).toBe(path);
  fireEvent.click(link);
  expect(dispatch).not.toHaveBeenCalled();
});

it('uses the browser-resolved target for protocol-relative links and long fragments', () => {
  const href = '//remote.example/long?filter[]=news#' + 'abc'.repeat(4000);
  const link = mount('<a href="' + href + '">Read</a>');
  fireEvent.click(link);
  showConfirmation();
  expect(screen.getByText(window.location.protocol + href)).toBeTruthy();
});

it.each([
  ['auxclick', { button: 1 }],
  ['contextmenu', { button: 2 }],
  ['click', { ctrlKey: true }],
  ['click', { metaKey: true }],
  ['click', { shiftKey: true }],
  ['click', { altKey: true }],
] as const)('preserves native %s %j and the original link target', (type, options) => {
  const link = mount('<a href="' + target + '">Read</a>');
  expect(fireEvent(link, new MouseEvent(type, { bubbles: true, cancelable: true, ...options }))).toBe(true);
  expect(link.href).toBe(target);
  expect(dispatch).not.toHaveBeenCalled();
});

it('respects clicks already handled by the content', () => {
  const link = mount('<a href="' + target + '">Read</a>', true, (event) => event.preventDefault());
  expect(fireEvent.click(link)).toBe(false);
  expect(dispatch).not.toHaveBeenCalled();
});

it('leaves ordinary EmojiHTML callers on their usual link behavior', () => {
  render(<EmojiHTML htmlString={'<a target="_blank" href="' + target + '">Read</a>'} />);
  expect(fireEvent.click(screen.getByRole('link'))).toBe(true);
  expect(dispatch).not.toHaveBeenCalled();
});
