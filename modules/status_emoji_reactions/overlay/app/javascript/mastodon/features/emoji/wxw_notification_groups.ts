import { isAxiosError } from 'axios';

import { importFetchedAccounts } from '@/mastodon/actions/importer';
import { apiRequestGet } from '@/mastodon/api';
import type { ApiNotificationGroupsResultJSON } from '@/mastodon/api_types/notifications';
import type { WxwReactionEmoji } from '@/mastodon/api_types/wxw_reaction';
import { compareId } from 'mastodon/compare_id';
import { usePendingItems } from 'mastodon/initial_state';
import { NOTIFICATIONS_GROUP_MAX_AVATARS } from '@/mastodon/models/notification_group';
import type { NotificationGroupFavourite } from '@/mastodon/models/notification_group';
import { createAppAsyncThunk } from '@/mastodon/store/typed_functions';

type FavouriteActors = Pick<NotificationGroupFavourite,
  'sampleAccountIds' | 'notifications_count' | 'wxw_reactions' | 'needsActorRefresh'
>;

export function latestNotificationId(group: Pick<NotificationGroupFavourite, 'page_max_id' | 'most_recent_notification_id'>) {
  // Paginated responses have an exact string ID. The single-group endpoint also returns numeric IDs.
  return String(group.page_max_id ?? group.most_recent_notification_id);
}

export function favouriteRefreshThrough(group: NotificationGroupFavourite) {
  const latest = latestNotificationId(group);
  return group.refreshThroughId && compareId(group.refreshThroughId, latest) > 0 ? group.refreshThroughId : latest;
}

export function mergeFavouriteActors(newer: FavouriteActors, older: FavouriteActors): FavouriteActors {
  const recent = new Set(newer.sampleAccountIds);
  const actors = new Set([...recent, ...older.sampleAccountIds]);
  const overlap = recent.size + older.sampleAccountIds.length - actors.size;
  const sampleAccountIds = [...actors].slice(0, NOTIFICATIONS_GROUP_MAX_AVATARS);
  const reactions: Record<string, WxwReactionEmoji> = {};

  for (const id of sampleAccountIds) {
    const selection = (recent.has(id) ? newer : older).wxw_reactions?.[id];
    if (selection) reactions[id] = selection;
  }

  // An actor outside the eight visible avatars may already be in the group.
  const needsActorRefresh = newer.needsActorRefresh === 'moderated' || older.needsActorRefresh === 'moderated'
    ? 'moderated'
    : newer.needsActorRefresh || older.needsActorRefresh ||
      (older.notifications_count > older.sampleAccountIds.length && newer.notifications_count > overlap) ||
      (newer.notifications_count > recent.size && older.notifications_count > overlap);

  return {
    sampleAccountIds,
    wxw_reactions: reactions,
    needsActorRefresh,
    notifications_count: needsActorRefresh
      ? Math.max(actors.size, newer.notifications_count, older.notifications_count)
      : newer.notifications_count + older.notifications_count - overlap,
  };
}

export const refreshFavouriteActors = createAppAsyncThunk(
  'notificationGroups/refreshFavouriteActors',
  async (notification: NotificationGroupFavourite, { dispatch, getState, signal, rejectWithValue }) => {
    const groupKey = notification.group_key;
    // max_id is exclusive. Slow mode only reads through a displayed or explicitly requested notification.
    const params = usePendingItems ? { max_id: String(BigInt(favouriteRefreshThrough(notification)) + 1n) } : undefined;
    try {
      const { accounts, notification_groups } = await apiRequestGet<ApiNotificationGroupsResultJSON>(
        `v2/notifications/${encodeURIComponent(groupKey)}`, params, { signal },
      );
      const group = notification_groups.find(item => item.group_key === groupKey && item.type === 'favourite');
      // Sidekiq may still be removing notifications after a successful mute or block.
      const { relationships } = getState();
      if (group?.sample_account_ids.some(id =>
        relationships.getIn([id, 'muting_notifications']) || relationships.getIn([id, 'blocking']) ||
        relationships.getIn([id, 'domain_blocking']),
      )) return 'filtered' as const;
      if (group) dispatch(importFetchedAccounts(accounts));
      return group;
    } catch (error) {
      if (isAxiosError(error) && error.response?.status === 404) return null;
      return rejectWithValue({ error, skipAlert: true });
    }
  },
);
