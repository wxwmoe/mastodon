import { IntlProvider } from 'react-intl';
import { Provider } from 'react-redux';
import { MemoryRouter } from 'react-router-dom';

import { configureStore } from '@reduxjs/toolkit';
import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react';
import { Map as ImmutableMap } from 'immutable';
import { afterEach, expect, it, vi } from 'vitest';

import { FocusTargetProvider } from '@/mastodon/components/navigation_focus_target';
import { patchProfile } from '@/mastodon/reducers/slices/profile_edit';

import { BioModal } from '../bio_modal';

vi.mock('mastodon/initial_state', async original => {
  const state = await original();
  return {
    ...state,
    initialState: {
      ...state.initialState,
      meta: { locale: 'en', ...state.initialState?.meta },
      compose: { ...state.initialState?.compose, post_formats: {
        plain: 'text/plain', mfm: 'text/x.misskeymarkdown', markdown: 'text/markdown', html: 'text/html',
      } },
    },
  };
});
vi.mock('@/mastodon/components/emoji/picker_button', () => ({ EmojiPickerButton: () => null }));
vi.mock('@/mastodon/reducers/slices/profile_edit', async original => ({
  ...await original(),
  patchProfile: Object.assign(vi.fn(() => ({ type: 'test/save' })), {
    fulfilled: { match: (action) => action.type === 'test/saved' },
  }),
}));

afterEach(() => { cleanup(); vi.clearAllMocks(); });

function open(formats, selected, saved, bio = '**raw**', defaultFormat = 'plain') {
  const initial = {
    compose: ImmutableMap({ default_format: defaultFormat, format: 'html' }),
    profileEdit: { profile: { bio, contentType: selected, wxwNoteMimeTypes: formats } },
    server: { server: {} },
  };
  const store = configureStore({
    reducer: (state = initial) => state,
    middleware: (defaults) => defaults().concat(() => next => action =>
      action.type === 'test/save' ? Promise.resolve({ type: saved ? 'test/saved' : 'test/rejected' }) : next(action)),
  });
  const close = vi.fn();
  render(<Provider store={store}><IntlProvider locale='en'><MemoryRouter><FocusTargetProvider>
    <BioModal onClose={close} />
  </FocusTargetProvider></MemoryRouter></IntlProvider></Provider>);
  return close;
}

it.each([
  ['', 'text/plain', 'markdown', 'MD'],
  ['', 'text/html', 'markdown', 'MD'],
  ['existing', 'text/html', 'markdown', 'HTML'],
  ['existing', undefined, 'markdown', 'Plain text'],
  ['existing', 'text/plain', 'markdown', 'Plain text'],
  ['', 'text/plain', 'mfm', 'Plain text'],
])('selects the initial format for bio %j, stored %j and posting default %j', (bio, selected, defaultFormat, label) => {
  open(['text/plain', 'text/markdown', 'text/html'], selected, true, bio, defaultFormat);
  expect(screen.getByRole('button', { name: label }).title).toBe('Bio format');
});

it('can start a new bio in Misskey MFM when the profile module offers it', () => {
  open(['text/plain', 'text/x.misskeymarkdown', 'text/markdown', 'text/html'], 'text/plain', true, '', 'mfm');
  expect(screen.getByRole('button', { name: 'MFM' }).title).toBe('Bio format');
});

it('edits the raw source and submits the chosen profile format together with it', async () => {
  const close = open(['text/plain', 'text/x.misskeymarkdown', 'text/markdown', 'text/html'], 'text/markdown', true);
  const save = screen.getByRole('button', { name: 'Save' });
  const badge = within(save.parentElement).getByRole('button', { name: 'MD' });
  expect(badge.title).toBe('Bio format');
  fireEvent.click(badge);
  const menu = within(await screen.findByRole('listbox', { name: 'Bio format' }));
  expect(menu.getAllByRole('option').map(o => o.textContent)).toEqual(['Plain text', 'Misskey MFM', 'Markdown', 'HTML']);
  const selected = menu.getByRole('option', { selected: true });
  expect(selected.textContent).toBe('Markdown');
  fireEvent.keyDown(selected, { key: 'ArrowUp' });
  const mfm = menu.getByRole('option', { name: 'Misskey MFM' });
  expect(document.activeElement).toBe(mfm);
  fireEvent.keyDown(mfm, { key: 'Enter' });
  expect(badge.textContent).toBe('MFM');
  expect(document.activeElement).toBe(badge);
  const text = screen.getByRole('textbox');
  expect(text.value).toBe('**raw**');
  fireEvent.change(text, { target: { value: '$[spin hello]' } });
  await act(async () => fireEvent.click(save));
  expect(patchProfile).toHaveBeenCalledWith({ note: '$[spin hello]', content_type: 'text/x.misskeymarkdown' });
  expect(close).toHaveBeenCalledTimes(1);
});

it('offers only enabled profile formats and keeps the draft open after a rejected save', async () => {
  const close = open(['text/plain', 'text/markdown', 'text/html'], undefined, false);
  const badge = screen.getByRole('button', { name: 'Plain text' });
  fireEvent.click(badge);
  const list = await screen.findByRole('listbox', { name: 'Bio format' });
  expect(within(list).getAllByRole('option').map(o => o.textContent)).toEqual(['Plain text', 'Markdown', 'HTML']);
  fireEvent.keyUp(document.activeElement, { key: 'Escape' });
  expect(screen.queryByRole('listbox')).toBeNull();
  expect(document.activeElement).toBe(badge);
  await act(async () => fireEvent.click(screen.getByRole('button', { name: 'Save' })));
  expect(close).not.toHaveBeenCalled();
  expect(screen.getByRole('textbox').value).toBe('**raw**');
});
