import { configureStore } from '@reduxjs/toolkit';
import { Provider } from 'react-redux';
import { fromJS } from 'immutable';
import { afterEach, expect, it } from 'vitest';

import { COMPOSE_REPLY } from '@/mastodon/actions/compose';
import { closeModal } from '@/mastodon/actions/modal';
import { VisibilityModal } from '@/mastodon/features/ui/components/visibility_modal';
import { composeReducer } from '@/mastodon/reducers/compose';
import { modalReducer } from '@/mastodon/reducers/modal';
import { useAppDispatch, useAppSelector } from '@/mastodon/store';
import { cleanup, fireEvent, render, screen } from '@/testing/rendering';

import { wxwComposeVisibilityParams } from '../../util/wxw_remote_visibility';
import { VisibilityButton } from '../visibility_button';

afterEach(cleanup);

function ComposeVisibility() {
  const modal = useAppSelector((state) => state.modal.stack.first());
  const dispatch = useAppDispatch();
  return (
    <>
      <VisibilityButton />
      {modal && (
        <VisibilityModal
          {...modal.modalProps}
          onClose={() => dispatch(closeModal({ modalType: modal.modalType }))}
        />
      )}
    </>
  );
}

function startReply(defaultPrivacy = 'public') {
  const store = configureStore({
    reducer: { compose: composeReducer, modal: modalReducer },
    preloadedState: {
      compose: composeReducer(undefined, { type: '@@INIT' }).set('default_privacy', defaultPrivacy),
    },
    middleware: (defaults) => defaults({ serializableCheck: false }),
  });
  store.dispatch({
    type: COMPOSE_REPLY,
    status: fromJS({
      id: '123', account: { id: '42', acct: 'alice' }, mentions: [], spoiler_text: '',
      visibility: 'public', wxw_remote_visibility: 'private',
    }),
  });
  render(<Provider store={store}><ComposeVisibility /></Provider>);
  openDialog();
  return () => wxwComposeVisibilityParams(store.getState().compose).wxw_remote_visibility;
}

const openDialog = () => fireEvent.click(screen.getByTitle('Change post privacy'));
const save = () => fireEvent.click(screen.getByRole('button', { name: 'Save' }));
const localAudience = /^Visibility /;
const remoteAudience = /^Other server visibility /;

function selectAudience(field, option) {
  fireEvent.click(screen.getByRole('button', { name: field }));
  fireEvent.click(screen.getByRole('option', { name: option }));
}

it.each([false, true])('preserves the inherited audience when reversing a local change (reopen: %s)', (reopen) => {
  const remoteParam = startReply();
  selectAudience(localAudience, /^Followers/);
  if (reopen) {
    save();
    expect(remoteParam()).toBeNull();
    openDialog();
  }
  selectAudience(localAudience, /^Public/);
  save();
  expect(remoteParam()).toBe('private');
});

it('follows the local audience after explicitly selecting the same remote audience', () => {
  const remoteParam = startReply();
  selectAudience(localAudience, /^Followers/);
  selectAudience(remoteAudience, /^Followers/);
  selectAudience(localAudience, /^Public/);
  save();
  expect(remoteParam()).toBeNull();
});

it('can replace the inherited audience with a stricter remote audience', () => {
  const remoteParam = startReply();
  selectAudience(remoteAudience, /^Specific people/);
  save();
  expect(remoteParam()).toBe('direct');
});

it('keeps the parent audience when starting with a stricter local posting default', () => {
  const remoteParam = startReply('direct');
  selectAudience(localAudience, /^Public/);
  save();
  expect(remoteParam()).toBe('private');
});
