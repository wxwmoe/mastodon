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
vi.mock('@/mastodon/initial_state', async original => ({
  ...await original(),
  me: '1',
  get initialState() { return getInitialState(); },
  get reactionBarVisibility() { return getInitialState()?.meta.wxw_reaction_bar ?? 'auto'; },
}));
vi.mock('@/mastodon/actions/settings', async original => ({ ...await original(), changeSetting: vi.fn(() => ({ type: 'SETTING_CHANGE' })) }));
vi.mock('../wxw_reaction_store', () => ({
  fetchReactionAccounts: vi.fn(),
  updateReaction: vi.fn(() => async () => true),
  useStatusReactions: vi.fn(id => [useSelector(state => selectReactionRows(state, id)), null]),
}));
vi.mock('../wxw_reaction_image', () => ({ ReactionImage: () => null, isCustomReaction: () => true }));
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
  vi.clearAllMocks();
});

it.each([
  ['auto', false, true], ['auto', true, false], ['always', true, true], ['never', false, false],
])('uses %s grouping in the detail view=%s', async (mode, detailed, grouped) => {
  getInitialState.mockReturnValue({ meta: { wxw_reaction_merge: mode } });
  fetchReactionAccounts.mockReturnValue(async () => ({ accounts: [] }));
  const remote = { name: 'cat@peer.test', count: 3, match: true };
  mount('cat', [{ name: 'cat', count: 2 }, remote, { name: 'cat@different.test', count: 1 }], undefined, detailed);
  const counts = screen.getAllByRole('button', { name: new RegExp('^' + messages['wxw_reactions.accounts'] + ' ') });
  expect(counts.map(button => button.getAttribute('aria-label').split(' ').at(-1))).toEqual(grouped ? ['5', '1'] : ['3', '2', '1']);
  expect(screen.getAllByRole('button', { pressed: true })).toHaveLength(1);
  await act(async () => { fireEvent.click(counts[0]); });
  expect(fetchReactionAccounts).toHaveBeenCalledWith('1', grouped ? 'cat' : remote.name, grouped || undefined);
});

it('fills the timeline with 16 merged chips and shows More only for additional groups', () => {
  const copies = Array.from({ length: 22 }, (_, i) => ({ name: 'cat@site' + i, count: 1, match: true }));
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
