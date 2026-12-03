import { IntlProvider } from 'react-intl';
import { Provider } from 'react-redux';
import { MemoryRouter } from 'react-router-dom';

import { configureStore } from '@reduxjs/toolkit';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';

import { apiPatchProfile } from '@/mastodon/api/accounts';
import { FocusTargetProvider } from '@/mastodon/components/navigation_focus_target';

import { NameModal } from '../name_modal';

vi.mock('@/mastodon/components/emoji/picker_button', () => ({ EmojiPickerButton: () => null }));
vi.mock('@/mastodon/api/accounts', async original => ({ ...await original(), apiPatchProfile: vi.fn() }));
vi.mock('@/mastodon/actions/accounts', async original => ({ ...await original(), fetchAccount: () => ({ type: 'test/fetch' }) }));

afterEach(cleanup);

it('keeps the proposed name after server validation and closes after the corrected name saves', async () => {
  const store = configureStore({ reducer: (state = { profileEdit: { profile: { displayName: 'old' } }, server: { server: {} } }) => state });
  const close = vi.fn();
  render(<Provider store={store}><IntlProvider locale='en'><MemoryRouter><FocusTargetProvider>
    <NameModal onClose={close} />
  </FocusTargetProvider></MemoryRouter></IntlProvider></Provider>);
  const input = screen.getByRole('textbox');
  const save = screen.getByRole('button', { name: 'Save' });
  const name = 'a'.repeat(94) + ':cat:b';
  apiPatchProfile.mockRejectedValueOnce(new Error('422')).mockResolvedValueOnce({ id: '1', fields: [], featured_tags: [] });
  fireEvent.change(input, { target: { value: name } });
  await act(async () => fireEvent.click(save));
  expect(close).not.toHaveBeenCalled();
  expect(input.value).toBe(name);
  fireEvent.change(input, { target: { value: ':cat:' } });
  await act(async () => fireEvent.click(save));
  expect(apiPatchProfile).toHaveBeenLastCalledWith({ display_name: ':cat:' });
  expect(close).toHaveBeenCalledOnce();
});
