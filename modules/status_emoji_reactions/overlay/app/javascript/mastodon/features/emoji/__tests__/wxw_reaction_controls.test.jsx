import { cloneElement, useState } from 'react';
import { IntlProvider } from 'react-intl';
import { Provider, useDispatch, useSelector } from 'react-redux';
import { MemoryRouter } from 'react-router-dom';

import { configureStore } from '@reduxjs/toolkit';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { fromJS } from 'immutable';
import { afterEach, expect, it, vi } from 'vitest';

import { changeSetting } from '@/mastodon/actions/settings';
import { ConfirmationModal } from '@/mastodon/features/ui/components/confirmation_modals/confirmation_modal';
import messages from '@/mastodon/locales/zh-CN.json';

import { reduceReactionStatus, selectReactionRows } from '../wxw_reaction_state';
import { fetchReactionAccounts, updateReaction, useStatusReactions } from '../wxw_reaction_store';
import { StatusReactionPicker, StatusReactionRow } from '../wxw_reactions';

const getInitialState = vi.hoisted(() => vi.fn());
const getPage = vi.hoisted(() => vi.fn());
vi.mock('@/mastodon/api', async original => ({ ...await original(), default: () => ({ get: getPage }) }));
vi.mock('@/mastodon/initial_state', async original => ({
  ...await original(),
  me: '1',
  get initialState() { return getInitialState(); },
  get reactionBarVisibility() { return getInitialState()?.meta.wxw_reaction_bar ?? 'auto'; },
}));
vi.mock('@/mastodon/actions/settings', async original => ({ ...await original(), changeSetting: vi.fn(() => ({ type: 'SETTING_CHANGE' })) }));
vi.mock('../wxw_reaction_store', async original => ({
  reactionAccountsPath: (await original()).reactionAccountsPath,
  fetchReactionAccounts: vi.fn(),
  updateReaction: vi.fn(() => async () => true),
  useStatusReactions: vi.fn(id => [useSelector(state => selectReactionRows(state, id)), null]),
}));
vi.mock('../wxw_reaction_image', () => ({ ReactionImage: ({ row }) => row.url ? <img src={row.url} alt='' /> : null, isCustomReaction: () => true }));
vi.mock('@/mastodon/features/compose/containers/emoji_picker_dropdown_container', () => ({
  default: function Picker({ onPickEmoji, trigger, triggerTitle }) {
    const [open, setOpen] = useState(false);
    const toggle = () => setOpen(!open);
    const pick = name => {
      setOpen(false);
      onPickEmoji(name === '❤' || name === '☀' ? { native: name } : { id: name, custom: true });
    };
    return <>
      {trigger ? cloneElement(trigger, { onClick: toggle, title: triggerTitle }) : <button aria-label={triggerTitle} onClick={toggle}>+</button>}
      {open && ['cat', 'fox', '❤', '☀'].map(name => <button key={name} onClick={() => pick(name)}>{'pick ' + name}</button>)}
    </>;
  },
}));

function pickFrom(button, name) {
  fireEvent.click(button);
  fireEvent.click(screen.getByText('pick ' + name));
}

function Modal() {
  const props = useSelector(state => state.modal);
  const dispatch = useDispatch();
  return props && <ConfirmationModal {...props} onClose={() => dispatch({ type: 'CLOSE' })} />;
}

function mount(own, names = ['cat', 'fox'], onFavourite, detailed = false) {
  const rows = names.map(name => typeof name === 'string' ? { name, count: 1 } : name);
  const record = fromJS({ statuses: { '1': { wxw_own_reaction: own, wxw_reactions: rows } } });
  const initial = {
    statuses: record.get('statuses'),
    meta: fromJS({ locale: 'en', emoji_style: 'twemoji' }),
    emojis: { custom: {} },
    modal: null,
    getIn([field, ...path]) { return this[field]?.getIn(path); },
  };
  const store = configureStore({
    reducer: (state = initial, action) => {
      if (action.type === 'MODAL_OPEN') return { ...state, modal: action.payload.modalProps };
      if (action.type === 'CLOSE') return { ...state, modal: null };
      if (action.type.startsWith('WXW_REACTION_')) return { ...state, statuses: state.statuses.update('1', status => reduceReactionStatus(status, action)) };
      return state;
    },
    middleware: defaults => defaults({ serializableCheck: false }),
  });
  render(<Provider store={store}><IntlProvider locale='zh-CN' messages={messages}><MemoryRouter>
    <StatusReactionPicker id='1'><button title={messages['status.remove_favourite']} onClick={onFavourite}>♥</button></StatusReactionPicker>
    <StatusReactionRow id='1' acct='cat' detailed={detailed} />
    <Modal />
  </MemoryRouter></IntlProvider></Provider>);
  return store;
}

afterEach(() => {
  cleanup();
  vi.useRealTimers();
  getInitialState.mockReset();
  getPage.mockReset();
  vi.clearAllMocks();
});

it.each([
  ['auto', false, true], ['auto', true, false], ['always', true, true], ['never', false, false],
])('uses %s grouping in the detail view=%s', async (mode, detailed, grouped) => {
  getInitialState.mockReturnValue({ meta: { wxw_reaction_merge: mode } });
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: [] }));
  const remote = { name: 'cat@peer.test', count: 3, reactable: true };
  mount('cat', [{ name: 'cat', count: 2 }, remote, { name: 'cat@different.test', count: 1 }], undefined, detailed);
  const counts = screen.getAllByRole('button', { name: new RegExp('^' + messages['wxw_reactions.accounts'] + ' ') });
  expect(counts.map(button => button.getAttribute('aria-label').split(' ').at(-1))).toEqual(grouped ? ['5', '1'] : ['3', '2', '1']);
  expect(screen.getAllByRole('button', { pressed: true })).toHaveLength(1);
  const displayedName = grouped ? 'cat' : remote.name;
  await act(async () => { fireEvent.click(counts[0]); });
  expect(fetchReactionAccounts).toHaveBeenCalledWith('1', displayedName, grouped || undefined, undefined);
  expect(screen.getByRole('dialog').querySelector('small')?.textContent).toBe(':' + displayedName + ':');
  expect(counts[0].previousElementSibling.getAttribute('aria-label')).toContain(displayedName);
  if (!grouped) {
    await act(async () => { fireEvent.click(counts[1]); });
    expect(screen.getByRole('dialog').querySelector('small')?.textContent).toBe(':cat:');
  }
});

it('opens the roster for an unavailable local emoji until a live update makes it available', async () => {
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: [] }));
  const store = mount(null, [{ name: 'quiet', count: 1, reactable: false }]);
  const chip = screen.getByRole('button', { name: 'quiet · ' + messages['wxw_reactions.accounts'] + ' 1' });
  expect(chip.closest('.wxw-reaction-chip').hasAttribute('data-reactable')).toBe(false);
  await act(async () => fireEvent.click(chip));
  expect(fetchReactionAccounts).toHaveBeenCalledOnce();
  expect(updateReaction).not.toHaveBeenCalled();
  act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', reactions: [{ name: 'quiet', count: 2 }] }));
  await act(async () => fireEvent.click(screen.getByRole('button', { name: /quiet/, pressed: false })));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'quiet' }), false);
});

it('allows withdrawing an unavailable local emoji after a live update', async () => {
  const store = mount('quiet', ['quiet']);
  act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', reactions: [{ name: 'quiet', count: 1, reactable: false }] }));
  const chip = screen.getByRole('button', { pressed: true });
  expect(chip.closest('.wxw-reaction-chip').hasAttribute('data-reactable')).toBe(false);
  fireEvent.click(chip);
  await act(async () => fireEvent.click(screen.getByRole('button', { name: '撤回' })));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'quiet', reactable: false }), true);
});

it.each([true, undefined])('fills the timeline with 16 merged chips and shows More only for additional groups (reactable=%s)', reactable => {
  const copies = Array.from({ length: 22 }, (_, i) => ({ name: 'cat@site' + i, count: 1, bytes: 120, reactable }));
  const others = Array.from({ length: 16 }, (_, i) => 'other' + i);
  const more = () => screen.queryByRole('link', { name: messages['wxw_reactions.more_types'] });
  const counts = () => screen.getAllByRole('button', { name: new RegExp('^' + messages['wxw_reactions.accounts'] + ' ') });
  mount(null, [...copies, ...others.slice(0, 15)]);
  expect(counts()).toHaveLength(16);
  expect(more()).toBeNull();
  cleanup();
  mount('other15', [...copies, ...others]);
  expect(counts()).toHaveLength(16);
  expect(more()).toBeTruthy();
  expect(screen.getByRole('button', { pressed: true }).getAttribute('aria-label')).toContain('other15');
});

it.each([['auto', false, true], ['always', true, true], ['auto', true, false], ['never', false, false]])(
  'uses %s for remote-only groups in detail=%s', async (mode, detailed, merged) => {
    getInitialState.mockReturnValue({ meta: { wxw_reaction_merge: mode } });
    fetchReactionAccounts.mockReturnValue(async () => ({ accounts: [] }));
    const first = { name: 'cat@a.test', bytes: 40, count: 1 };
    mount(null, [first, { name: 'cat@b.test', bytes: 40, count: 3 }, { name: 'cat@c.test', bytes: 41, count: 2 }], undefined, detailed);
    const label = messages['wxw_reactions.accounts'];
    const button = screen.getByRole('button', { name: first.name + ' · ' + label + (merged ? ' 4' : ' 1') });
    await act(async () => fireEvent.click(button));
    expect(screen.getByText(':' + first.name + ':')).toBeTruthy();
    expect(fetchReactionAccounts).toHaveBeenCalledWith('1', first.name, merged || undefined, merged ? first.bytes : undefined);
    expect(updateReaction).not.toHaveBeenCalled();
  },
);

it('keeps the first remote label until the entire group disappears and reads accounts from a live source', async () => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
  fetchReactionAccounts.mockImplementation((_id, name) => async () => ({
    accounts: [{ id: '2', acct: 'reader@' + name.split('@')[1], display_name: 'Reader', avatar: '/avatar.png', avatar_static: '/avatar.png' }],
  }));
  const a = { name: 'cat@a.test', count: 2, bytes: 40, url: '/a.gif' };
  const b = { name: 'cat@b.test', count: 1, bytes: 40, url: '/b.gif' };
  const store = mount(null, [a]);
  const change = (...reactions) => act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', reactions }));
  const chip = (name, count) => screen.getByRole('button', { name: name + ' · ' + messages['wxw_reactions.accounts'] + ' ' + count });
  change(b);
  fireEvent.mouseOver(chip(a.name, 3), { relatedTarget: document.body });
  await act(() => vi.advanceTimersByTimeAsync(250));
  expect(fetchReactionAccounts).toHaveBeenCalledExactlyOnceWith('1', a.name, true, a.bytes);
  act(() => store.dispatch({ type: 'WXW_REACTION_SNAPSHOT', snapshot: { reactions: [b, a] } }));
  expect(chip(a.name, 3)).toBeTruthy();
  change({ name: a.name, count: 0 });
  expect(screen.getByText(':' + a.name + ':')).toBeTruthy();
  expect(screen.getByRole('dialog').querySelector('img').getAttribute('src')).toBe(a.url);
  fireEvent.click(screen.getByRole('button', { name: messages['wxw_reactions.accounts'] + ' 1' }));
  expect(screen.getByText(':' + a.name + ':')).toBeTruthy();
  expect(screen.getByTitle('@reader@a.test')).toBeTruthy();
  expect(fetchReactionAccounts).toHaveBeenCalledTimes(1);
  fireEvent.click(chip(a.name, 1));
  expect(screen.queryByRole('dialog')).toBeNull();
  await act(async () => fireEvent.click(chip(a.name, 1)));
  expect(fetchReactionAccounts).toHaveBeenLastCalledWith('1', b.name, true, b.bytes);
  expect(screen.getByText(':' + b.name + ':')).toBeTruthy();
  expect(screen.getByTitle('@reader@b.test')).toBeTruthy();
  expect(screen.getByRole('dialog').querySelector('img').getAttribute('src')).toBe(b.url);
  change({ name: b.name, count: 0 });
  expect(screen.queryByRole('dialog')).toBeNull();
  expect(screen.queryByRole('button', { name: /cat@a.test/ })).toBeNull();
  change(b, a);
  expect(chip(b.name, 3)).toBeTruthy();
  expect(updateReaction).not.toHaveBeenCalled();
});

it('remembers a remote label only after the group is shown and keeps it through a temporary overflow', () => {
  getInitialState.mockReturnValue({ meta: { wxw_reaction_order: 'available' } });
  const local = Array.from({ length: 16 }, (_, i) => ({ name: 'local' + i, count: 1 }));
  const a = { name: 'cat@a.test', bytes: 40, count: 1 };
  const b = { ...a, name: 'cat@b.test' };
  const c = { ...a, name: 'cat@c.test' };
  const store = mount(null, [...local, a, b]);
  const change = (...reactions) => act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', reactions }));
  const label = () => screen.queryByRole('button', { name: /^cat@/ })?.getAttribute('aria-label');
  expect(label()).toBeUndefined();
  change({ ...a, count: 0 }, { ...local[0], count: 0 });
  expect(label()).toContain(b.name);
  change(local[0], c);
  expect(label()).toBeUndefined();
  change({ ...b, count: 0 }, { ...local[0], count: 0 });
  expect(label()).toContain(b.name);
});

function roster(start, length) {
  return Array.from({ length }, (_, i) => {
    const id = String(start + i);
    return { id, acct: 'user' + id, display_name: 'User ' + id, avatar: '/avatar.png', avatar_static: '/avatar.png' };
  });
}

it.each(['hover', 'click'])('keeps focus while paging with +N from the %s preview', async entry => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: roster(1, 10), next_max_id: '100' }));
  getPage.mockResolvedValueOnce({ data: { accounts: roster(11, 40), next_max_id: '60' } })
    .mockResolvedValueOnce({ data: { accounts: roster(51, 2), next_max_id: null } });
  const store = mount(null, [{ name: 'cat@a.test', bytes: 40, count: 1 }, { name: 'cat@b.test', bytes: 40, count: 52 }]);
  const trigger = screen.getByRole('button', { name: messages['wxw_reactions.accounts'] + ' 53' });
  if (entry === 'hover') {
    fireEvent.mouseOver(trigger, { relatedTarget: document.body });
    await act(() => vi.advanceTimersByTimeAsync(250));
  } else {
    await act(async () => fireEvent.click(trigger));
  }
  expect(screen.getByText('+43')).toBeTruthy();
  expect(getPage).not.toHaveBeenCalled();
  act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', reactions: [{ name: 'cat@a.test', count: 0 }] }));
  const more = screen.getByText('+42');
  act(() => more.focus());
  await act(async () => fireEvent.click(more));
  expect(document.activeElement).toBe(screen.getByText('+2'));
  expect(screen.getByTitle('@user1')).toBeTruthy();
  expect(screen.getByTitle('@user50')).toBeTruthy();
  expect(getPage).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/1/reactions/cat/accounts?merged=true&bytes=40',
    { params: { max_id: '100', limit: 40 }, signal: expect.anything() });
  fireEvent.mouseOut(screen.getByRole('dialog'), { relatedTarget: document.body });
  await act(() => vi.advanceTimersByTimeAsync(250));
  await act(async () => fireEvent.click(screen.getByText('+2')));
  expect(getPage).toHaveBeenLastCalledWith('/api/v1/wxw/statuses/1/reactions/cat/accounts?merged=true&bytes=40',
    { params: { max_id: '60', limit: 40 }, signal: expect.anything() });
  expect(screen.getByTitle('@user52')).toBeTruthy();
  expect(document.activeElement).toBe(screen.getByTitle('@user51'));
  expect(screen.queryByText(/^\+\d+$/)).toBeNull();
  expect(fetchReactionAccounts).toHaveBeenCalledTimes(1);
});

it('uses the cursor even when the displayed count is stale in either direction', async () => {
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: roster(1, 10), next_max_id: '99' }));
  getPage.mockResolvedValueOnce({ data: { accounts: roster(11, 1), next_max_id: null } });
  const store = mount(null, [{ name: 'cat', count: 8 }]);
  await act(async () => fireEvent.click(screen.getByRole('button', { name: messages['wxw_reactions.accounts'] + ' 8' })));
  expect(screen.getByText('+1')).toBeTruthy();
  act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', reactions: [{ name: 'cat', count: 60 }] }));
  await act(async () => fireEvent.click(screen.getByText('+50')));
  expect(screen.getByTitle('@user11')).toBeTruthy();
  expect(screen.queryByText(/^\+\d+$/)).toBeNull();
});

it.each([
  ['an empty final page', [], false, '@user10'],
  ['focus moved during the request', roster(11, 2), true, '@user1'],
])('preserves account focus on %s', async (_description, accounts, moveFocus, expected) => {
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: roster(1, 10), next_max_id: '99' }));
  let finish;
  getPage.mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }));
  mount(null, [{ name: 'cat', count: 12 }]);
  await act(async () => fireEvent.click(screen.getByRole('button', { name: messages['wxw_reactions.accounts'] + ' 12' })));
  const more = screen.getByText('+2');
  act(() => more.focus());
  fireEvent.click(more);
  expect(document.activeElement).toBe(more);
  if (moveFocus) act(() => screen.getByTitle('@user1').focus());
  await act(async () => finish({ data: { accounts, next_max_id: null } }));
  expect(screen.queryByText('+2')).toBeNull();
  expect(document.activeElement).toBe(screen.getByTitle(expected));
});

it('cancels a pending page when the list closes and ignores repeat clicks while loading', async () => {
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: roster(1, 10), next_max_id: '99' }));
  let finish;
  getPage.mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }));
  mount(null, [{ name: 'cat', count: 37 }]);
  const trigger = screen.getByRole('button', { name: messages['wxw_reactions.accounts'] + ' 37' });
  await act(async () => fireEvent.click(trigger));
  const more = screen.getByText('+27');
  fireEvent.click(more);
  fireEvent.click(more);
  expect(more.disabled).toBe(false);
  expect(more.getAttribute('aria-disabled')).toBe('true');
  expect(getPage).toHaveBeenCalledTimes(1);
  const { signal } = getPage.mock.lastCall[1];
  fireEvent.click(trigger);
  expect(signal.aborted).toBe(true);
  await act(async () => finish({ data: { accounts: [], next_max_id: null } }));
  expect(screen.queryByRole('dialog')).toBeNull();
});

it('keeps the accounts preview open when repositioning moves the pointer back onto the reaction', async () => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: [] }));
  mount(null, ['cat']);
  const trigger = screen.getByRole('button', { name: /cat/, pressed: false });
  fireEvent.mouseOver(trigger, { relatedTarget: document.body });
  await act(() => vi.advanceTimersByTimeAsync(250));
  const panel = screen.getByRole('dialog');

  fireEvent.mouseOut(trigger, { relatedTarget: panel });
  fireEvent.mouseOut(panel, { relatedTarget: trigger });
  await act(() => vi.advanceTimersByTimeAsync(250));
  expect(screen.queryByRole('dialog')).toBe(panel);

  fireEvent.mouseOut(trigger, { relatedTarget: document.body });
  await act(() => vi.advanceTimersByTimeAsync(250));
  expect(screen.queryByRole('dialog')).toBeNull();
});

it('renders adjacent nickname emojis from the responder and leaves the rest of the name as text', async () => {
  const account = {
    id: '2', acct: 'alice@peer.test', display_name: '<b>Alice</b>:cat::cat:',
    avatar: '/avatar.png', avatar_static: '/avatar.png',
    emojis: [{ shortcode: 'cat', url: '/peer.gif', static_url: '/peer.png' }],
  };
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: [account] }));
  mount(null, ['cat']);
  fireEvent.click(screen.getByRole('button', { name: messages['wxw_reactions.accounts'] + ' 1' }));
  const images = await screen.findAllByAltText(':cat:');
  expect(images.map(img => img.getAttribute('src'))).toEqual(['/peer.png', '/peer.png']);
  const label = screen.getByText('<b>Alice</b>');
  expect(label.querySelector('b')).toBeNull();
  fireEvent.mouseEnter(label);
  expect(images.map(img => img.getAttribute('src'))).toEqual(['/peer.gif', '/peer.gif']);
});

it('passes both avatar variants from the accounts list to the Mastodon avatar', async () => {
  const account = { id: '2', acct: 'alice@peer.test', display_name: 'Alice', avatar: '/alice.gif', avatar_static: '/alice.png' };
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: [account] }));
  mount(null, ['cat']);
  fireEvent.click(screen.getByRole('button', { name: messages['wxw_reactions.accounts'] + ' 1' }));
  const link = await screen.findByRole('link', { name: 'Alice' });
  const img = link.querySelector('img');
  expect(img.getAttribute('src')).toBe('/alice.png');
  fireEvent.mouseEnter(img);
  expect(img.getAttribute('src')).toBe('/alice.gif');
});

it.each(['picker', 'row', 'plus'])('confirms a change from the %s before writing or remembering the new reaction', async source => {
  if (source === 'picker') getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'tray' } });
  mount('cat');
  const choose = () => {
    if (source === 'row') fireEvent.click(screen.getByRole('button', { name: /fox/, pressed: false }));
    else pickFrom(screen.getByText(source === 'plus' ? '+' : '♥'), 'fox');
  };
  choose();
  expect(screen.getByRole('heading', { name: '要更改回应吗？' })).toBeTruthy();
  fireEvent.click(screen.getByRole('button', { name: '取消' }));
  expect(updateReaction).not.toHaveBeenCalled();
  expect(changeSetting).not.toHaveBeenCalled();
  choose();
  await act(async () => fireEvent.click(screen.getByRole('button', { name: '更改' })));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'fox' }), false);
  expect(changeSetting).toHaveBeenCalledOnce();
});

it('ignores the current picker choice and confirms removal from its chip', async () => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'tray' } });
  mount('cat');
  pickFrom(screen.getByText('♥'), 'cat');
  expect(screen.queryByRole('heading')).toBeNull();
  expect(updateReaction).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { pressed: true }));
  expect(screen.getByRole('heading', { name: '要取消回应吗？' })).toBeTruthy();
  await act(async () => fireEvent.click(screen.getByRole('button', { name: '撤回' })));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'cat' }), true);
  expect(changeSetting).not.toHaveBeenCalled();
});

it('uses the native unfavourite tooltip and removes a lone heart directly', async () => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'tray' } });
  mount('❤️', ['❤️']);
  await act(async () => fireEvent.click(screen.getByTitle(messages['status.remove_favourite'])));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', { name: '❤️' }, true);
  expect(screen.queryByRole('heading')).toBeNull();
});

it.each([null, '❤️', 'cat'])('uses the native favourite button in direct mode when my reaction is %s', own => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'direct' } });
  const onFavourite = vi.fn();
  mount(own, ['❤️', 'cat'], onFavourite);
  fireEvent.click(screen.getByText('♥'));
  expect(onFavourite).toHaveBeenCalledOnce();
  expect(screen.queryByText('pick cat')).toBeNull();
  expect(screen.queryByRole('heading')).toBeNull();
  expect(updateReaction).not.toHaveBeenCalled();
});

it('still confirms removal from a selected chip in direct mode', async () => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'direct' } });
  mount('cat');
  fireEvent.click(screen.getByRole('button', { pressed: true }));
  expect(screen.getByRole('heading', { name: '要取消回应吗？' })).toBeTruthy();
  await act(async () => fireEvent.click(screen.getByRole('button', { name: '撤回' })));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'cat' }), true);
});

it('adds the first reaction from the favourite button in tray mode', () => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'tray' } });
  mount(null);
  expect(screen.queryByText('+')).toBeNull();
  pickFrom(screen.getByText('♥'), 'cat');
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'cat' }), false);
  expect(screen.queryByRole('heading')).toBeNull();
});

it.each([['❤', '❤️'], ['☀', '☀️']])('allows a plain favourite to select the emoji presentation of %s', (picked, name) => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'tray' } });
  const store = mount(null, ['❤️']);
  act(() => store.dispatch({ type: 'WXW_REACTION_PERSONAL_CHANGED', id: '1', own: null, legacy_favourite: true, seq: '1', reactions: [] }));
  pickFrom(screen.getByText('♥'), picked);
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name }), false);
  expect(screen.queryByRole('heading')).toBeNull();
});

it.each([{ names: [] }, { names: ['❤️'] }])('shows only the add button with $names when the bar is always shown in direct mode', ({ names }) => {
  getInitialState.mockReturnValue({ meta: { wxw_reaction_bar: 'always' } });
  const onFavourite = vi.fn();
  mount(null, names, onFavourite);
  fireEvent.click(screen.getByText('♥'));
  expect(onFavourite).toHaveBeenCalledOnce();
  const plus = screen.getByRole('button', { name: messages['wxw_reactions.add'] });
  expect(plus.closest('.wxw-reaction-row').querySelector('.wxw-reaction-chip')).toBeNull();
  pickFrom(plus, 'fox');
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'fox' }), false);
});

it.each(['direct', 'tray'])('shows the automatic row on the first non-heart update and gives only direct mode a plus (%s)', mode => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: mode } });
  const store = mount(null, ['❤️']);
  const plus = () => screen.queryByText('+');
  expect(plus()).toBeNull();
  act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', id: '1', reactions: [{ name: 'cat', count: 1 }] }));
  expect(screen.getByRole('button', { name: /cat/, pressed: false })).toBeTruthy();
  expect(Boolean(plus())).toBe(mode === 'direct');
  act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', id: '1', reactions: [{ name: 'cat', count: 0 }] }));
  expect(plus()).toBeNull();
});

it('keeps the picker on the favourite button even when tray mode requests an always-visible bar', () => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'tray', wxw_reaction_bar: 'always' } });
  mount(null);
  expect(screen.queryByText('+')).toBeNull();
  pickFrom(screen.getByText('♥'), 'cat');
  expect(updateReaction).toHaveBeenCalledOnce();
});

it.each(['direct', 'tray'])('skips the reaction row and uses native favourites when hidden in %s mode', mode => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: mode, wxw_reaction_bar: 'never' } });
  const onFavourite = vi.fn();
  mount('cat', ['cat'], onFavourite);
  expect(document.querySelector('.wxw-reaction-row')).toBeNull();
  expect(useStatusReactions).not.toHaveBeenCalled();
  fireEvent.click(screen.getByText('♥'));
  expect(onFavourite).toHaveBeenCalledOnce();
  expect(updateReaction).not.toHaveBeenCalled();
});

it('places the plus after the visible reactions and before More without using a reaction slot', () => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'direct' } });
  mount(null, Array.from({ length: 18 }, (_, i) => 'emoji' + i));
  const plus = screen.getByRole('button', { name: messages['wxw_reactions.add'] });
  const row = plus.closest('.wxw-reaction-row');
  const chips = row.querySelectorAll('.wxw-reaction-chip');
  const more = screen.getByRole('link', { name: messages['wxw_reactions.more_types'] });
  expect(chips).toHaveLength(16);
  expect(chips[15].nextElementSibling).toBe(plus);
  expect(plus.nextElementSibling).toBe(more.parentElement);
});

it('shows the selected chip immediately and hides the row when only a heart remains', () => {
  getInitialState.mockReturnValue({ meta: { wxw_favourite_button: 'tray' } });
  const store = mount(null, ['❤️']);
  const own = name => act(() => store.dispatch({ type: 'WXW_REACTION_PERSONAL_CHANGED', own: name }));
  const chip = () => screen.queryByRole('button', { name: /cat/, pressed: true })?.closest('.wxw-reaction-chip');
  expect(chip()).toBeUndefined();
  own('cat');
  const selected = chip();
  expect(selected?.querySelector('.animated-number')?.textContent).toBe('1');
  own('cat');
  expect(chip()).toBe(selected);
  act(() => store.dispatch({ type: 'WXW_REACTION_UPDATE', reactions: [{ name: 'cat', count: 1 }] }));
  expect(chip()).toBe(selected);
  expect(chip()?.textContent).toBe('1');
  own(null);
  expect(screen.queryByRole('button', { name: /cat/, pressed: false })).toBeNull();
  expect(chip()).toBeUndefined();
});
