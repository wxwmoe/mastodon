import { configureStore } from '@reduxjs/toolkit';
import { afterEach, expect, it, vi } from 'vitest';

import { blockAccountSuccess, muteAccountSuccess } from '@/mastodon/actions/accounts_typed';
import { blockDomainSuccess } from '@/mastodon/actions/domain_blocks_typed';
import { fetchNotificationsGap } from 'mastodon/actions/notification_groups';
import { apiFetchNotificationGroups } from 'mastodon/api/notifications';
import settings from 'mastodon/reducers/settings';
import { apiRequestGet } from '@/mastodon/api';
import { refreshFavouriteActors } from '@/mastodon/features/emoji/wxw_notification_groups';
import { createNotificationGroupFromJSON, createNotificationGroupFromNotificationJSON, NOTIFICATIONS_GROUP_MAX_AVATARS } from '@/mastodon/models/notification_group';
import { notificationGroupsReducer } from '@/mastodon/reducers/notification_groups';
import { notificationToMap } from '@/mastodon/reducers/notifications';
import { relationshipsReducer } from '@/mastodon/reducers/relationships';

const preferences = vi.hoisted(() => ({ pending: false }));
vi.mock('mastodon/api/notifications', async original => ({ ...await original(), apiFetchNotificationGroups: vi.fn() }));
vi.mock('@/mastodon/api', async original => ({ ...await original(), apiRequestGet: vi.fn() }));
vi.mock('mastodon/initial_state', async original => ({
  ...await original(),
  get usePendingItems() { return preferences.pending; },
}));
afterEach(() => { preferences.pending = false; });

const cat = { name: 'cat@peer.example', url: '/cat.gif', static_url: '/cat.png' };
const notice = (actor, reaction, id = actor) => ({
  id, type: 'favourite', created_at: '2026-11-25T00:00:00Z',
  group_key: 'favourite-10', account: { id: actor }, status: { id: '10' },
  ...(reaction && { wxw_reaction: reaction }),
});

const receive = (state, id, actor, reaction) => notificationGroupsReducer(state, {
  type: 'notificationGroups/processNew/fulfilled',
  payload: { notification: notice(actor, reaction, id), groupedTypes: ['favourite'] },
});
const flush = state => notificationGroupsReducer(state, { type: 'notificationGroups/loadPending' });
const groupJSON = (ids, count, reactions, latest = '100') => ({
  group_key: 'favourite-10', type: 'favourite', status_id: '10', notifications_count: count,
  sample_account_ids: ids, wxw_reactions: reactions, most_recent_notification_id: latest,
  page_min_id: '80', page_max_id: latest, latest_page_notification_at: '2026-11-25T00:00:00Z',
});
const load = group => notificationGroupsReducer(undefined, {
  type: 'notificationGroups/fetch/fulfilled', payload: [group],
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

it.each([false, true])('counts a changing actor once and shows their latest selection (slow mode %s)', slow => {
  preferences.pending = slow;
  let state = load(groupJSON(['2', '1'], 2, { '2': cat }));
  state = flush(receive(state, '101', '1', cat));
  expect(state.groups[0]).toMatchObject({
    sampleAccountIds: ['1', '2'], notifications_count: 2, wxw_reactions: { '1': cat, '2': cat },
    most_recent_notification_id: '101',
  });
  state = receive(state, '102', '1', { name: '🎉' });
  state = receive(state, '103', '3', cat);
  state = flush(receive(state, '104', '1'));
  state = flush(receive(state, '102', '1', { name: '🎉' }));
  state = flush(receive(state, '104', '1'));
  expect(state.groups[0]).toMatchObject({
    sampleAccountIds: ['1', '3', '2'], notifications_count: 3, most_recent_notification_id: '104',
  });
  expect(state.groups[0].wxw_reactions).toEqual({ '2': cat, '3': cat });
});

it.each([false, true])('preserves all eight avatar slots and reconciles an unsampled actor (slow mode %s)', slow => {
  preferences.pending = slow;
  const ids = Array.from({ length: NOTIFICATIONS_GROUP_MAX_AVATARS }, (_, i) => String(i + 1));
  let state = load(groupJSON(ids, ids.length, { '8': cat }));
  state = flush(receive(state, '101', '8', cat));
  expect(state.groups[0].sampleAccountIds).toEqual(['8', ...ids.slice(0, -1)]);
  state = flush(receive(state, '102', '9', cat));
  expect(state.groups[0].notifications_count).toBe(9);
  expect(state.groups[0].needsActorRefresh).toBeFalsy();

  state = flush(receive(state, '103', '7'));
  const sample = ['7', '9', '8', '1', '2', '3', '4', '5'];
  expect(state.groups[0].sampleAccountIds).toEqual(sample);
  expect(state.groups[0].notifications_count).toBe(9);
  expect(state.groups[0].needsActorRefresh).toBe(true);
  const reconcile = group => notificationGroupsReducer(state, {
    type: 'notificationGroups/refreshFavouriteActors/fulfilled', meta: { arg: state.groups[0] }, payload: group,
  });
  state = reconcile(groupJSON(ids, 8, {}, '101'));
  expect(state.groups[0].sampleAccountIds).toEqual(sample);
  state = reconcile(groupJSON(sample, 9, { '8': cat, '9': cat }, '103'));
  expect(state.groups[0].needsActorRefresh).toBeFalsy();
  expect(state.groups[0].notifications_count).toBe(9);

  state = flush(receive(state, '104', '10', cat));
  const updated = groupJSON(['10', ...sample.slice(0, -1)], 10, { '8': cat, '9': cat, '10': cat }, '104');
  state = reconcile(updated);
  expect(state.groups[0].sampleAccountIds).toEqual(updated.sample_account_ids);
  expect(state.groups[0].notifications_count).toBe(10);
  expect(state.groups[0].wxw_reactions).toEqual(updated.wxw_reactions);
});

it.each([false, true])('reconciles a late notification from another actor without moving it to the front (slow mode %s)', slow => {
  preferences.pending = slow;
  let state = load(groupJSON(['1', '2'], 2, {}));
  state = flush(receive(state, '102', '1', cat));
  state = flush(receive(state, '101', '2', { name: '🎉' }));
  expect(state.groups[0]).toMatchObject({
    most_recent_notification_id: '102', notifications_count: 2,
    sampleAccountIds: ['1', '2'], needsActorRefresh: true,
  });
  const snapshot = groupJSON(['1', '2'], 2, { '1': cat, '2': { name: '🎉' } }, '102');
  state = notificationGroupsReducer(state, {
    type: 'notificationGroups/refreshFavouriteActors/fulfilled', meta: { arg: state.groups[0] }, payload: snapshot,
  });
  expect(state.groups[0].wxw_reactions).toEqual(snapshot.wxw_reactions);
  expect(state.groups[0].needsActorRefresh).toBe(false);
});

it('keeps the latest selection when a slow-mode batch overlaps the displayed group', () => {
  preferences.pending = true;
  let state = load(groupJSON(['1'], 1, { '1': cat }));
  state = receive(state, '99', '1', { name: '🎉' });
  state = flush(receive(state, '101', '2', cat));
  expect(state.groups[0]).toMatchObject({
    notifications_count: 2, sampleAccountIds: ['2', '1'],
    wxw_reactions: { '1': cat, '2': cat },
  });
});

it('keeps an older group in place when slow mode flushes a late event', () => {
  preferences.pending = true;
  const newest = { ...groupJSON(['3'], 1, {}, '110'), group_key: 'favourite-20', status_id: '20' };
  let state = notificationGroupsReducer(undefined, {
    type: 'notificationGroups/fetch/fulfilled', payload: [newest, groupJSON(['1', '2'], 2, {})],
  });
  state = flush(receive(state, '99', '2', cat));
  expect(state.groups.filter(g => g.type !== 'gap').map(g => g.group_key)).toEqual(['favourite-20', 'favourite-10']);
  expect(state.groups[1].needsActorRefresh).toBe(true);
});

it('discards a refresh started before a notification mute even when the latest ID still matches', () => {
  const ids = ['1', '2', '3', '4', '5', '6', '7', '8'];
  let state = receive(load(groupJSON(ids, 15, { '2': cat })), '101', '9', cat);
  const previous = state.groups[0];
  state = notificationGroupsReducer(state, muteAccountSuccess({ relationship: { id: '2', muting_notifications: true } }));
  const refreshed = (arg, actors, count) => notificationGroupsReducer(state, {
    type: 'notificationGroups/refreshFavouriteActors/fulfilled', meta: { arg },
    payload: groupJSON(actors, count, {}, '101'),
  });
  state = refreshed(previous, previous.sampleAccountIds, 16);
  expect(state.groups[0].sampleAccountIds).not.toContain('2');
  expect(state.groups[0].wxw_reactions).not.toHaveProperty('2');
  expect(state.groups[0].needsActorRefresh).toBe('moderated');
  state = refreshed(state.groups[0], ['9', '1', '3', '4', '5', '6', '7', '8'], 15);
  expect(state.groups[0]).toMatchObject({ notifications_count: 15, needsActorRefresh: false });
});

it.each([false, true])('accepts live and single-group updates with the Rails ID types (slow mode %s)', slow => {
  preferences.pending = slow;
  let state = load({ ...groupJSON(['1'], 1, {}, '100'), most_recent_notification_id: 100 });
  state = flush(receive(state, '102', '2', cat));
  state = flush(receive(state, '101', '3', cat));
  const snapshot = { ...groupJSON(['2', '3', '1'], 3, {}, '102'), most_recent_notification_id: 102 };
  delete snapshot.page_max_id;
  state = notificationGroupsReducer(state, {
    type: refreshFavouriteActors.fulfilled.type, meta: { arg: state.groups[0] }, payload: snapshot,
  });
  expect(state.groups[0]).toMatchObject({ sampleAccountIds: ['2', '3', '1'], notifications_count: 3, needsActorRefresh: false });
});

it.each([false, true])('invalidates an in-flight snapshot for each additional late actor (slow mode %s)', slow => {
  preferences.pending = slow;
  let state = load(groupJSON(['1'], 1, {}, '105'));
  state = flush(receive(state, '103', '2', cat));
  const first = state.groups[0];
  state = flush(receive(state, '104', '3', cat));
  const second = state.groups[0];
  const refresh = (arg, actors) => notificationGroupsReducer(state, {
    type: refreshFavouriteActors.fulfilled.type, meta: { arg }, payload: groupJSON(actors, actors.length, {}, '105'),
  });
  state = refresh(first, ['1', '2']);
  expect(state.groups[0].needsActorRefresh).toBe(true);
  state = refresh(second, ['1', '3', '2']);
  expect(state.groups[0]).toMatchObject({ notifications_count: 3, sampleAccountIds: ['1', '3', '2'], needsActorRefresh: false });
});

it.each([false, true])('keeps a later group first for the read marker (slow mode %s)', slow => {
  preferences.pending = slow;
  const newest = { ...groupJSON(['3'], 1, {}, '110'), group_key: 'favourite-20', status_id: '20' };
  let state = notificationGroupsReducer(undefined, {
    type: 'notificationGroups/fetch/fulfilled', payload: [newest, groupJSON(['1'], 1, {}, '100')],
  });
  state = flush(receive(state, '105', '2', cat));
  expect(state.groups.map(group => group.page_max_id)).toEqual(['110', '105']);
  state = notificationGroupsReducer(state, { type: 'notificationGroups/markAsRead' });
  expect(state.readMarkerId).toBe('110');
});

it.each([false, true])('keeps the full REST gap and its neighbours when a delayed favourite arrives (slow mode %s)', slow => {
  preferences.pending = slow;
  const row = id => ({ ...groupJSON([id], 1, {}, id), group_key: 'favourite-' + id, page_min_id: id });
  const gap = { type: 'gap', maxId: '110', sinceId: '90' };
  const olderGap = { type: 'gap', maxId: '88' };
  let state = notificationGroupsReducer(undefined, {
    type: 'notificationGroups/fetch/fulfilled', payload: [row('110'), gap, row('90'), row('88'), olderGap],
  });
  state = flush(receive(state, '105', '2', cat));
  expect(state.groups[1]).toEqual(gap);
  state = notificationGroupsReducer(state, {
    type: 'notificationGroups/fetchGap/fulfilled', meta: { arg: { gap } },
    payload: { notifications: [row('109'), { ...row('105'), group_key: 'favourite-10' }, row('90')] },
  });
  expect(state.groups.map(item => item.page_max_id ?? item)).toEqual(['110', '109', '105', '90', '88', olderGap]);
});

it.each([false, true])('preserves a newer streamed roster when an older gap response arrives (slow mode %s)', slow => {
  preferences.pending = slow;
  const row = (key, id) => ({ ...groupJSON(['1'], 1, {}, id), group_key: key, page_min_id: id });
  const gap = { type: 'gap', maxId: '110', sinceId: '90' };
  const older = row('favourite-10', '100');
  const tail = row('favourite-3', '90');
  let state = notificationGroupsReducer(undefined, {
    type: 'notificationGroups/fetch/fulfilled', payload: [row('favourite-1', '110'), gap, older, tail],
  });
  state = flush(receive(state, '105', '2', cat));
  state = notificationGroupsReducer(state, {
    type: 'notificationGroups/fetchGap/fulfilled', meta: { arg: { gap } },
    payload: { notifications: [row('favourite-2', '108'), older, tail] },
  });
  expect(state.groups.map(group => group.page_max_id)).toEqual(['110', '108', '105', '90']);
  expect(state.groups[2]).toMatchObject({ sampleAccountIds: ['2', '1'], notifications_count: 2, wxw_reactions: { '2': cat } });
});

it.each([
  ['mute', muteAccountSuccess({ relationship: { id: '2', muting: true, muting_notifications: true } })],
  ['block', blockAccountSuccess({ relationship: { id: '2', blocking: true } })],
  ['domain block', blockDomainSuccess({ domain: 'peer.example', accounts: ['2'] })],
])('rejects stale server samples during asynchronous %s cleanup', async (_, action) => {
  const store = configureStore({
    reducer: { notificationGroups: notificationGroupsReducer, relationships: relationshipsReducer },
    middleware: defaults => defaults({ serializableCheck: false }),
  });
  const group = () => store.getState().notificationGroups.groups[0];
  store.dispatch({ type: 'notificationGroups/fetch/fulfilled', payload: [groupJSON(['1', '2', '3'], 12, { '2': cat })] });
  store.dispatch({
    type: 'notificationGroups/processNew/fulfilled',
    payload: { notification: notice('4', cat, '101'), groupedTypes: ['favourite'] },
  });
  store.dispatch(action);
  const count = group().notifications_count;
  const refresh = async actors => {
    vi.mocked(apiRequestGet).mockResolvedValueOnce({ accounts: [], notification_groups: [groupJSON(actors, 13, {}, '101')] });
    await store.dispatch(refreshFavouriteActors(group()));
  };
  await refresh(['4', '1', '2', '3']);
  expect(group()).toMatchObject({ sampleAccountIds: ['4', '1', '3'], notifications_count: count, needsActorRefresh: 'moderated' });
  await refresh(['4', '1', '3']);
  expect(group().needsActorRefresh).toBe(false);
});

it('accepts a lower visible ID after removing the newest actor and clears a group that disappeared', () => {
  const other = { ...groupJSON(['7'], 1, {}, '104'), group_key: 'favourite-20' };
  let state = notificationGroupsReducer(undefined, {
    type: 'notificationGroups/fetch/fulfilled', payload: [groupJSON(['4', '3', '1'], 12, {}, '105'), other],
  });
  state = notificationGroupsReducer(state, muteAccountSuccess({ relationship: { id: '4', muting_notifications: true } }));
  const run = payload => notificationGroupsReducer(state, {
    type: refreshFavouriteActors.fulfilled.type, meta: { arg: state.groups.find(group => group.group_key === 'favourite-10') }, payload,
  });
  const earlier = { ...groupJSON(['3', '1'], 2, {}, '101'), latest_page_notification_at: '2026-11-24T00:00:00Z' };
  state = run(earlier);
  expect(state.groups.map(group => group.page_max_id)).toEqual(['104', '101']);
  expect(state.groups[1]).toMatchObject({
    notifications_count: 2, needsActorRefresh: false, most_recent_notification_id: '101',
    latest_page_notification_at: earlier.latest_page_notification_at,
  });
  state = receive(state, '103', '5', cat);
  expect(state.groups[1]).toMatchObject({ most_recent_notification_id: '103', sampleAccountIds: ['5', '3', '1'] });
  state = notificationGroupsReducer(state, muteAccountSuccess({ relationship: { id: '3', muting_notifications: true } }));
  state = run(null);
  expect(state.groups.map(group => group.group_key)).toEqual(['favourite-20']);
});

it('retains moderation when an overlapping slow-mode batch loses its newest actor', () => {
  preferences.pending = true;
  let state = load(groupJSON(['1'], 1, { '1': cat }));
  state = receive(state, '99', '1', { name: '🎉' });
  state = receive(state, '101', '2', cat);
  state = receive(state, '102', '3', cat);
  state = notificationGroupsReducer(state, muteAccountSuccess({ relationship: { id: '3', muting_notifications: true } }));
  state = flush(state);
  expect(state.groups[0].needsActorRefresh).toBe('moderated');
  state = notificationGroupsReducer(state, {
    type: refreshFavouriteActors.fulfilled.type, meta: { arg: state.groups[0] }, payload: groupJSON(['2', '1'], 2, { '2': cat }, '101'),
  });
  expect(state.groups[0]).toMatchObject({ page_max_id: '101', sampleAccountIds: ['2', '1'], notifications_count: 2, needsActorRefresh: false });
});

it('keeps a newer actor in the slow queue until the user displays it', () => {
  preferences.pending = true;
  let state = load(groupJSON(['1', '2'], 2, {}, '20'));
  state = flush(receive(state, '19', '3', cat));
  const displayed = state.groups[0];
  state = receive(state, '21', '4', cat);
  state = notificationGroupsReducer(state, {
    type: refreshFavouriteActors.fulfilled.type, meta: { arg: displayed },
    payload: groupJSON(['4', '1', '3', '2'], 4, { '4': cat }, '21'),
  });
  expect(state.groups[0]).toBe(displayed);
  expect(state.pendingGroups[0].sampleAccountIds).toEqual(['4']);
  state = flush(state);
  expect(state.groups[0]).toMatchObject({ page_max_id: '21', sampleAccountIds: ['4', '1', '2'] });
});

it('bounds slow-mode reads at the displayed ID without rounding a Snowflake', async () => {
  preferences.pending = true;
  const store = configureStore({ reducer: { notificationGroups: notificationGroupsReducer, relationships: relationshipsReducer } });
  const group = createNotificationGroupFromJSON(groupJSON(['1'], 1, {}, '117700000000000001'));
  vi.mocked(apiRequestGet).mockResolvedValueOnce({ accounts: [], notification_groups: [] });
  await store.dispatch(refreshFavouriteActors(group));
  expect(apiRequestGet).toHaveBeenLastCalledWith('v2/notifications/favourite-10', { max_id: '117700000000000002' }, expect.anything());
});

it.each([false, true])('keeps a verified roster when an older page has the same head (slow mode %s)', slow => {
  preferences.pending = slow;
  const old = groupJSON(['1', '2', '3'], 3, { '2': cat }, '100');
  const gap = { type: 'gap', maxId: '110', sinceId: '90' };
  let state = notificationGroupsReducer(undefined, { type: 'notificationGroups/fetch/fulfilled', payload: [gap, old] });
  state = notificationGroupsReducer(state, muteAccountSuccess({ relationship: { id: '2', muting_notifications: true } }));
  state = notificationGroupsReducer(state, {
    type: refreshFavouriteActors.fulfilled.type, meta: { arg: state.groups[1] }, payload: groupJSON(['1', '3'], 2, {}, '100'),
  });
  state = notificationGroupsReducer(state, {
    type: 'notificationGroups/fetchGap/fulfilled', meta: { arg: { gap } }, payload: { notifications: [old] },
  });
  expect(state.groups[0]).toMatchObject({ sampleAccountIds: ['1', '3'], notifications_count: 2, wxw_reactions: {} });
});

it.each([false, true])('finishes an in-flight page without restoring moderated actors or groups (removed %s)', async removed => {
  const gap = { type: 'gap', maxId: '110', sinceId: '90' };
  const old = groupJSON(['2', '1'], 2, {}, '105');
  const other = { ...groupJSON(['8'], 1, {}, '108'), group_key: 'favourite-20' };
  const store = configureStore({
    reducer: { notificationGroups: notificationGroupsReducer, relationships: relationshipsReducer, settings },
    middleware: defaults => defaults({ serializableCheck: false }),
  });
  const groups = () => store.getState().notificationGroups.groups;
  store.dispatch({ type: 'notificationGroups/fetch/fulfilled', payload: [gap, old] });
  const response = Promise.withResolvers();
  vi.mocked(apiFetchNotificationGroups).mockReturnValueOnce(response.promise);
  const page = store.dispatch(fetchNotificationsGap({ gap }));
  expect(apiFetchNotificationGroups).toHaveBeenCalled();
  store.dispatch(muteAccountSuccess({ relationship: { id: '2', muting_notifications: true } }));
  store.dispatch({
    type: refreshFavouriteActors.fulfilled.type, meta: { arg: groups()[1] }, payload: groupJSON(['1'], 1, {}, '100'),
  });
  if (removed) store.dispatch(muteAccountSuccess({ relationship: { id: '1', muting_notifications: true } }));
  response.resolve({ notifications: [other, old], accounts: [], statuses: [], links: [] });
  await page.unwrap();
  expect(store.getState().notificationGroups.gapModeration).toEqual({});
  expect(groups().map(group => group.page_max_id)).toEqual(removed ? ['108'] : ['108', '100']);
});

it.each([[false, false], [true, false], [false, true], [true, true]])('accepts a later page head during pagination (slow %s, unrelated mute %s)', async (slow, muteOtherGroup) => {
  preferences.pending = slow;
  const old = groupJSON(['1'], 1, {}, '100');
  const gap = { type: 'gap', maxId: '110', sinceId: '90' };
  const store = configureStore({
    reducer: { notificationGroups: notificationGroupsReducer, relationships: relationshipsReducer, settings },
    middleware: defaults => defaults({ serializableCheck: false }),
  });
  const unrelated = { ...groupJSON(['8', '9'], 2, {}, '90'), group_key: 'favourite-2' };
  store.dispatch({ type: 'notificationGroups/fetch/fulfilled', payload: [gap, old, unrelated] });
  const response = Promise.withResolvers();
  vi.mocked(apiFetchNotificationGroups).mockReturnValueOnce(response.promise);
  const page = store.dispatch(fetchNotificationsGap({ gap }));
  store.dispatch({ type: 'notificationGroups/processNew/fulfilled', payload: { notification: notice('2', cat, '105'), groupedTypes: ['favourite'] } });
  if (slow) store.dispatch({ type: 'notificationGroups/loadPending' });
  if (muteOtherGroup) store.dispatch(muteAccountSuccess({ relationship: { id: '9', muting_notifications: true } }));
  response.resolve({ accounts: [], statuses: [], notifications: [groupJSON(['3', '2', '1'], 3, { '2': cat }, '108')] });
  await page.unwrap();
  expect(store.getState().notificationGroups.groups[0]).toMatchObject({ page_max_id: '108', notifications_count: 3, sampleAccountIds: ['3', '2', '1'] });
});

it.each(['none', 'stream', 'poll'])('keeps the requested page limit through intervening %s updates in slow mode', async intervening => {
  preferences.pending = true;
  const old = groupJSON(['1'], 1, {}, '100');
  const other = { ...groupJSON(['8', '9'], 2, {}, '90'), group_key: 'favourite-20' };
  const gap = { type: 'gap', maxId: '110', sinceId: '90' };
  const store = configureStore({
    reducer: { notificationGroups: notificationGroupsReducer, relationships: relationshipsReducer, settings },
    middleware: defaults => defaults({ serializableCheck: false }),
  });
  const displayed = () => store.getState().notificationGroups.groups.find(g => g.group_key === old.group_key);
  const stream = (id, actor) => store.dispatch({
    type: 'notificationGroups/processNew/fulfilled', payload: { notification: notice(actor, cat, id), groupedTypes: ['favourite'] },
  });
  store.dispatch({ type: 'notificationGroups/fetch/fulfilled', payload: [gap, old, other] });
  const response = Promise.withResolvers();
  vi.mocked(apiFetchNotificationGroups).mockReturnValueOnce(response.promise);
  const page = store.dispatch(fetchNotificationsGap({ gap }));
  stream('105', '2');
  stream('103', '3');
  store.dispatch({ type: 'notificationGroups/loadPending' });
  store.dispatch(muteAccountSuccess({ relationship: { id: '9', muting_notifications: true } }));
  const actors = intervening === 'none' ? ['4', '2', '3', '1'] : ['4', '6', '2', '3', '1'];
  const snapshot = groupJSON(actors, actors.length, {}, '108');
  response.resolve({ accounts: [], statuses: [], notifications: [snapshot] });
  await page.unwrap();
  if (intervening === 'stream') stream('106', '6');
  if (intervening === 'poll') store.dispatch({
    type: 'notificationGroups/pollRecentNotifications/fulfilled', payload: { notifications: [groupJSON(['6', '2', '3', '1'], 4, {}, '106')] },
  });
  if (intervening !== 'none') store.dispatch({ type: 'notificationGroups/loadPending' });
  stream('109', '7');
  expect(displayed().sampleAccountIds).not.toContain('7');
  vi.mocked(apiRequestGet).mockResolvedValueOnce({ accounts: [], notification_groups: [snapshot] });
  await store.dispatch(refreshFavouriteActors(displayed()));
  expect(apiRequestGet).toHaveBeenLastCalledWith('v2/notifications/favourite-10', { max_id: '109' }, expect.anything());
  expect(displayed()).toMatchObject({ page_max_id: '108', notifications_count: actors.length, sampleAccountIds: actors });
  expect(store.getState().notificationGroups.pendingGroups[0].sampleAccountIds).toEqual(['7']);
});
