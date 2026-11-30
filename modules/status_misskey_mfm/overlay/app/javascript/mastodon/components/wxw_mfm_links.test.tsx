import { IntlProvider } from 'react-intl';

import { MemoryRouter, useLocation } from 'react-router-dom';

import { act, cleanup, fireEvent, render } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';

import { HashtagMenuController } from 'mastodon/features/ui/components/hashtag_menu_controller';

import { HoverCardController } from './hover_card_controller';
import { HandledLink } from './status/handled_link';
import { RichText } from './wxw_rich_text';

const dispatch = vi.hoisted(() => vi.fn());
vi.mock('mastodon/store', async () => ({
  ...(await import('mastodon/store/typed_functions')),
  useAppSelector: () => undefined,
  useAppDispatch: () => dispatch,
}));
vi.mock('mastodon/components/dropdown_menu', () => ({
  DropdownMenu: () => null,
}));
vi.mock('mastodon/components/hover_card_account', () => ({
  HoverCardAccount: () => null,
}));
vi.mock('mastodon/components/popover', () => ({
  Popover: ({ isOpen }: { isOpen: boolean }) =>
    isOpen ? <output>Open</output> : null,
}));
vi.mock('mastodon/initial_state', async (original) => ({
  ...(await original<Record<string, unknown>>()),
  initialState: { meta: { wxw_mfm_animation: 'off' } },
}));

afterEach(() => {
  cleanup();
  dispatch.mockClear();
  vi.useRealTimers();
});

const mentions = new Map([
  ['/@alice', { id: '7', acct: 'alice' }],
  ['/@bob', { id: '8', acct: 'bob' }],
]);

const CurrentPath = () => <output>{useLocation().pathname}</output>;

function mount(body: string) {
  return render(
    <IntlProvider locale='en'>
      <MemoryRouter>
        <div className='modal-root' />
        <RichText
          htmlString={'<div class="wxw-mfm-root">' + body + '</div>'}
          onElement={(el, { key, ...props }, children) =>
            el instanceof HTMLAnchorElement ? (
              <HandledLink
                {...props}
                key={String(key)}
                href={el.href}
                text={el.textContent}
                hashtagAccountId='42'
                mention={mentions.get(el.getAttribute('href') ?? '')}
              >
                {children}
              </HandledLink>
            ) : undefined
          }
        />
        <CurrentPath />
        <HashtagMenuController />
        <HoverCardController />
      </MemoryRouter>
    </IntlProvider>,
  );
}

function hover(target: Element) {
  fireEvent.mouseEnter(target);
  const move = new MouseEvent('mousemove', { bubbles: true });
  Object.defineProperties(move, {
    movementX: { value: 1 },
    movementY: { value: 0 },
  });
  fireEvent(target, move);
  act(() => {
    vi.advanceTimersByTime(1000);
  });
}

it.each([
  '<span class="wxw-mfm-blur"><a href="https://example.org/story">Read</a></span>',
  '<a href="https://example.org/story"><span class="wxw-mfm-blur">Read</span></a>',
])('reveals the text on the first click and opens the confirmation on the second: %s', (body) => {
  const { getByText, getByRole, queryByRole } = mount(body);
  expect(queryByRole('link')).toBeNull();
  expect(fireEvent.click(getByText('Read'))).toBe(false);
  expect(dispatch).not.toHaveBeenCalled();
  const link = getByRole('link');
  expect(link.getAttribute('href')).toBe('https://example.org/story');
  expect(fireEvent.click(link)).toBe(false);
  expect(dispatch).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
    type: 'MODAL_OPEN',
    payload: expect.objectContaining({ modalType: 'CONFIRM' }),
  }));
});

it.each([
  '<span class="wxw-mfm-blur"><a href="/tags/cat">#cat</a></span>',
  '<a href="/tags/cat"><span class="wxw-mfm-blur">#cat</span></a>',
])('reveals the blur before opening the hashtag menu for %s', (body) => {
  const { getByText, queryByRole, queryByText } = mount(body);
  fireEvent.click(getByText('#cat'));
  expect(queryByRole('button', { name: 'Show more' })).toBeNull();
  expect(queryByText('Open')).toBeNull();
  fireEvent.click(getByText('#cat'));
  expect(getByText('Open')).toBeTruthy();
});

it('shows a concealed mention card only after reveal', () => {
  vi.useFakeTimers();
  const { getByText, queryByText } = mount(
    '<span class="wxw-mfm-blur"><a href="/@alice">@alice</a></span>',
  );
  const mention = getByText('@alice');
  hover(mention);
  expect(queryByText('Open')).toBeNull();
  fireEvent.click(mention);
  hover(mention);
  expect(getByText('Open')).toBeTruthy();
});

it('closes the card on entering a concealed part of the same mention', () => {
  vi.useFakeTimers();
  const { getByRole, getByText, queryByText } = mount(
    '<a href="/@alice">@alice <span class="wxw-mfm-blur">hidden</span></a>',
  );
  hover(getByRole('link'));
  expect(getByText('Open')).toBeTruthy();
  fireEvent.mouseEnter(getByRole('button', { name: 'Show more' }));
  expect(queryByText('Open')).toBeNull();
});

it('closes the previous account card when the pointer enters a concealed mention', () => {
  vi.useFakeTimers();
  const { getByText, queryByText } = mount(
    '<a href="/@alice">@alice</a> <span class="wxw-mfm-blur"><a href="/@bob">@bob</a></span>',
  );
  const alice = getByText('@alice');
  const bob = getByText('@bob');
  hover(alice);
  expect(getByText('Open')).toBeTruthy();
  fireEvent.mouseLeave(alice, { relatedTarget: bob });
  hover(bob);
  expect(queryByText('Open')).toBeNull();
  expect(alice.hasAttribute('aria-describedby')).toBe(false);
  fireEvent.click(bob);
  hover(bob);
  expect(bob.getAttribute('aria-describedby')).toBe('hover-card');
});

it.each(['Enter', ' '])(
  'gives a wholly concealed link keyboard focus after %j reveals it',
  (key) => {
    const { getByRole, queryByRole, queryByText } = mount(
      '<a href="/tags/cat"><strong><span class="wxw-mfm-blur">#cat</span></strong></a>',
    );
    expect(queryByRole('link')).toBeNull();
    const disclosure = getByRole('button', { name: 'Show more' });
    disclosure.focus();
    fireEvent.keyDown(disclosure, { key });
    expect(queryByText('Open')).toBeNull();
    expect(document.activeElement).toBe(getByRole('link'));
  },
);

it('exposes an enclosing link as soon as any part of its label is revealed', () => {
  const { getAllByRole, getByRole, queryByRole, getByText } = mount(
    '<a href="/@bob"><span class="wxw-mfm-blur">one</span> <span class="wxw-mfm-blur">two</span></a>',
  );
  expect(queryByRole('link')).toBeNull();
  expect(getAllByRole('button', { name: 'Show more' })).toHaveLength(2);
  fireEvent.click(getByText('two'));
  expect(getByRole('link').getAttribute('href')).toBe('/@bob');
  expect(
    getByRole('button', { name: 'Show more' }).contains(getByText('one')),
  ).toBe(true);
});

it('keeps whitespace between concealed labels from activating the enclosing link', () => {
  const { getByText, getAllByRole } = mount(
    '<a href="/@bob"><span class="wxw-mfm-blur">one</span> <span class="wxw-mfm-blur">two</span></a>',
  );
  const link = getByText((_text, node) => node?.localName === 'a');
  fireEvent.mouseUp(link);
  fireEvent.click(link);
  expect(getByText('/')).toBeTruthy();
  expect(getAllByRole('button', { name: 'Show more' })).toHaveLength(2);
  fireEvent.click(getByText('one'));
  fireEvent.click(link);
  expect(getByText('/@bob')).toBeTruthy();
});

it('keeps an emoji outside the disclosure usable while its data loads', () => {
  const placeholder = '<span class="emojione emoji-loading" title="😀"></span>';
  const { getByRole, getByText } = mount(
    `<a href="/@bob">${placeholder}<span class="wxw-mfm-blur">hidden</span></a>`,
  );
  const link = getByRole('link');
  expect(link.contains(getByRole('button', { name: 'Show more' }))).toBe(true);
  fireEvent.click(link);
  expect(getByText('/@bob')).toBeTruthy();
  expect(getByRole('button', { name: 'Show more' })).toBeTruthy();
});
