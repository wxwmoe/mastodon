import { configureStore } from '@reduxjs/toolkit';
import { act, cleanup, render, waitFor } from '@testing-library/react';
import { Map as ImmutableMap } from 'immutable';
import { Provider, useSelector } from 'react-redux';
import { afterEach, expect, it, vi } from 'vitest';

import { muteAccountSuccess } from '@/mastodon/actions/accounts_typed';
import { apiRequestGet } from '@/mastodon/api';
import { NotificationFavourite } from '@/mastodon/features/notifications_v2/components/notification_favourite';
import { notificationGroupsReducer } from '@/mastodon/reducers/notification_groups';
import { relationshipsReducer } from '@/mastodon/reducers/relationships';

vi.mock('@/mastodon/api', async original => ({ ...await original(), apiRequestGet: vi.fn() }));
vi.mock('@/mastodon/features/notifications_v2/components/notification_group_with_status', () => ({
  NotificationGroupWithStatus: () => null,
}));

afterEach(() => { cleanup(); vi.mocked(apiRequestGet).mockReset(); });

function Card() {
  const group = useSelector(state => state.notificationGroups.groups[0]);
  return group && <NotificationFavourite notification={group} unread={false} />;
}

it('retries a pre-cleanup sample while the card is mounted and restores the other actor', async () => {
  const store = configureStore({
    reducer: {
      accounts: () => ImmutableMap(), statuses: () => ImmutableMap(),
      notificationGroups: notificationGroupsReducer, relationships: relationshipsReducer,
    },
    middleware: defaults => defaults({ serializableCheck: false }),
  });
  const sample = (ids, count) => ({
    type: 'favourite', group_key: 'favourite-10', status_id: '10', sample_account_ids: ids,
    notifications_count: count, most_recent_notification_id: 103, page_max_id: '103', page_min_id: '99',
  });
  const reply = ids => ({ accounts: [], notification_groups: [sample(ids, ids.length)] });
  let finishFirst;
  vi.mocked(apiRequestGet)
    .mockImplementationOnce(() => new Promise(resolve => { finishFirst = resolve; }))
    .mockResolvedValueOnce(reply(['1', '2', '3']))
    .mockResolvedValueOnce(reply(['1', '3']));
  store.dispatch({ type: 'notificationGroups/fetch/fulfilled', payload: [sample(['1', '2'], 2)] });
  render(<Provider store={store}><Card /></Provider>);
  act(() => store.dispatch({
    type: 'notificationGroups/processNew/fulfilled', payload: {
      groupedTypes: ['favourite'],
      notification: { id: '102', type: 'favourite', group_key: 'favourite-10', account: { id: '3' }, status: { id: '10' } },
    },
  }));
  await waitFor(() => expect(apiRequestGet).toHaveBeenCalledTimes(1));
  act(() => store.dispatch(muteAccountSuccess({ relationship: { id: '2', muting: true, muting_notifications: true } })));
  await act(async () => finishFirst(reply(['1', '2', '3'])));
  await waitFor(() => expect(apiRequestGet).toHaveBeenCalledTimes(2));
  expect(store.getState().notificationGroups.groups[0].sampleAccountIds).toEqual(['1']);
  await waitFor(() => expect(store.getState().notificationGroups.groups[0]).toMatchObject({
    sampleAccountIds: ['1', '3'], notifications_count: 2, needsActorRefresh: false,
  }), { timeout: 3000 });
  expect(apiRequestGet).toHaveBeenCalledTimes(3);
});
