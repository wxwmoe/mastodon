import { expect, it } from 'vitest';

import { createNotificationGroupFromJSON, createNotificationGroupFromNotificationJSON, NOTIFICATIONS_GROUP_MAX_AVATARS } from '@/mastodon/models/notification_group';
import { notificationGroupsReducer } from '@/mastodon/reducers/notification_groups';
import { notificationToMap } from '@/mastodon/reducers/notifications';

const cat = { name: 'cat@peer.example', url: '/cat.gif', static_url: '/cat.png' };
const notice = (actor, reaction) => ({
  id: actor, type: 'favourite', created_at: '2026-11-25T00:00:00Z',
  group_key: 'favourite-10', account: { id: actor }, status: { id: '10' },
  ...(reaction && { wxw_reaction: reaction }),
});

it('uses the actor artwork supplied by REST and realtime notifications', () => {
  expect(notificationToMap(notice('2', cat)).get('wxw_reaction').toJS()).toEqual(cat);
  expect(notificationToMap(notice('3')).get('wxw_reaction')).toBeUndefined();
  expect(createNotificationGroupFromNotificationJSON(notice('2', cat)).wxw_reactions).toEqual({ '2': cat });
  const group = createNotificationGroupFromJSON({
    group_key: 'favourite-10', type: 'favourite', status_id: '10', notifications_count: 2,
    sample_account_ids: ['2', '3'], wxw_reactions: { '2': cat },
  });
  expect(group.sampleAccountIds).toEqual(['2', '3']);
  expect(group.wxw_reactions).toEqual({ '2': cat });
});

it('retains only sampled actors and replaces their selection when another notification arrives', () => {
  const receive = (state, actor, reaction) => notificationGroupsReducer(state, {
    type: 'notificationGroups/processNew/fulfilled',
    payload: { notification: notice(actor, reaction), groupedTypes: ['favourite'] },
  });
  let state = receive(undefined, '1', cat);
  for (let i = 2; i <= NOTIFICATIONS_GROUP_MAX_AVATARS + 1; i++) {
    state = receive(state, String(i), cat);
  }
  const group = state.groups[0] ?? state.pendingGroups[0];
  expect(Object.keys(group.wxw_reactions).sort()).toEqual([...group.sampleAccountIds].sort());
  expect(group.wxw_reactions['1']).toBeUndefined();
  state = receive(state, '2');
  const latest = state.groups[0] ?? state.pendingGroups[0];
  expect(latest.wxw_reactions['2']).toBeUndefined();
  expect(latest.sampleAccountIds).toContain('2');
});
