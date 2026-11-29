import { IntlProvider } from 'react-intl';
import { Provider, useDispatch, useSelector } from 'react-redux';

import { configureStore } from '@reduxjs/toolkit';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { fromJS } from 'immutable';
import { afterEach, expect, it, vi } from 'vitest';

import { changeSetting } from '@/mastodon/actions/settings';
import { ConfirmationModal } from '@/mastodon/features/ui/components/confirmation_modals/confirmation_modal';
import messages from '@/mastodon/locales/zh-CN.json';

import { reduceReactionStatus, selectReactionRows } from '../wxw_reaction_state';
import { fetchReactionAccounts, updateReaction } from '../wxw_reaction_store';
import { StatusReactionPicker, StatusReactionRow } from '../wxw_reactions';

const getInitialState = vi.hoisted(() => vi.fn());
vi.mock('@/mastodon/initial_state', async original => ({
  ...await original(),
  me: '1',
  get initialState() { return getInitialState(); },
}));
vi.mock('@/mastodon/actions/settings', async original => ({ ...await original(), changeSetting: vi.fn(() => ({ type: 'SETTING_CHANGE' })) }));
vi.mock('../wxw_reaction_store', () => ({
  fetchReactionAccounts: vi.fn(),
  updateReaction: vi.fn(() => async () => true),
  useStatusReactions: id => [useSelector(state => selectReactionRows(state, id)), null],
}));
vi.mock('../wxw_reaction_image', () => ({ ReactionImage: () => null, isCustomReaction: () => true }));
vi.mock('@/mastodon/features/compose/containers/emoji_picker_dropdown_container', () => ({
  default: ({ onPickEmoji }) => ['cat', 'fox'].map(name =>
    <button key={name} onClick={() => onPickEmoji({ id: name, custom: true })}>{'pick ' + name}</button>),
}));

function Modal() {
  const props = useSelector(state => state.modal);
  const dispatch = useDispatch();
  return props && <ConfirmationModal {...props} onClose={() => dispatch({ type: 'CLOSE' })} />;
}

function mount(own, names = ['cat', 'fox'], onFavourite) {
  const record = fromJS({ statuses: { '1': { wxw_own_reaction: own, wxw_reactions: names.map(name => ({ name, count: 1 })) } } });
  const initial = {
    statuses: record.get('statuses'),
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
  render(<Provider store={store}><IntlProvider locale='zh-CN' messages={messages}>
    <StatusReactionPicker id='1'><button title={messages['status.remove_favourite']} onClick={onFavourite}>♥</button></StatusReactionPicker>
    <StatusReactionRow id='1' acct='cat' />
    <Modal />
  </IntlProvider></Provider>);
  return store;
}

afterEach(() => {
  cleanup();
  getInitialState.mockReset();
  vi.clearAllMocks();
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

it.each(['picker', 'row'])('confirms a change from the %s before writing or remembering the new reaction', async source => {
  mount('cat');
  const target = source === 'picker' ? screen.getByText('pick fox') : screen.getByRole('button', { name: /fox/, pressed: false });
  fireEvent.click(target);
  expect(screen.getByRole('heading', { name: '要更改回应吗？' })).toBeTruthy();
  fireEvent.click(screen.getByRole('button', { name: '取消' }));
  expect(updateReaction).not.toHaveBeenCalled();
  expect(changeSetting).not.toHaveBeenCalled();
  fireEvent.click(target);
  await act(async () => fireEvent.click(screen.getByRole('button', { name: '更改' })));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'fox' }), false);
  expect(changeSetting).toHaveBeenCalledOnce();
});

it('ignores the current picker choice and confirms removal from its chip', async () => {
  mount('cat');
  fireEvent.click(screen.getByText('pick cat'));
  expect(screen.queryByRole('heading')).toBeNull();
  expect(updateReaction).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { pressed: true }));
  expect(screen.getByRole('heading', { name: '要取消回应吗？' })).toBeTruthy();
  await act(async () => fireEvent.click(screen.getByRole('button', { name: '撤回' })));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'cat' }), true);
  expect(changeSetting).not.toHaveBeenCalled();
});

it('uses the native unfavourite tooltip and removes a lone heart directly', async () => {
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

it('adds the first reaction directly', async () => {
  mount(null);
  await act(async () => fireEvent.click(screen.getByText('pick cat')));
  expect(updateReaction).toHaveBeenCalledExactlyOnceWith('1', expect.objectContaining({ name: 'cat' }), false);
  expect(screen.queryByRole('heading')).toBeNull();
});

it('shows the selected chip immediately and hides the row when only a heart remains', () => {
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
