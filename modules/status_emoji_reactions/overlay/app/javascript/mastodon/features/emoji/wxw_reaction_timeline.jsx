import { useEffect, useLayoutEffect, useMemo, useRef } from 'react';
import { useDispatch } from 'react-redux';

import { reactionBarVisibility } from '@/mastodon/initial_state';

import { ReactionTimelineContext, releaseReactionTimeline, retainReactionPosts } from './wxw_reaction_store';
import { listenToReactionTimeline, reactionPageSize } from './wxw_reaction_subscriptions';

const edgeRows = 4;

export function ReactionTimeline({ timeline, children }) {
  const owner = useMemo(() => ({ timeline }), [timeline]);
  useEffect(() => () => releaseReactionTimeline(owner), [owner]);
  return <ReactionTimelineContext.Provider value={owner}>{children}</ReactionTimelineContext.Provider>;
}

export function ReactionStatusList(props) {
  return reactionBarVisibility === 'never' ? props.children : <SubscribedStatusList {...props} />;
}

function SubscribedStatusList({ timeline, statusIds, featuredStatusIds, bindToDocument, children }) {
  const dispatch = useDispatch();
  const previous = useRef(null);
  const list = useMemo(() => {
    function pageFor(id, anchor, state) {
      const article = anchor.closest('article[aria-posinset]');
      const index = Number(article?.getAttribute('aria-posinset')) - 1;
      const current = previous.current;
      if (index < 0 || current?.timeline !== timeline) return [id];
      const featured = current.featuredStatusIds?.size ?? 0;
      const length = featured + current.statusIds.size;
      const originalAt = i => {
        const item = i < featured ? current.featuredStatusIds.get(i) : current.statusIds.get(i - featured);
        const status = state.getIn(['statuses', item]);
        return status && (status.get('reblog') || item);
      };
      // Quoted posts can share an article with the timeline entry that contains them.
      if (index >= length || originalAt(index) !== id) return [id];
      const scroller = bindToDocument ? document.scrollingElement ?? document.body : article.closest('.scrollable');
      const top = scroller?.scrollTop ?? 0;
      const scroll = current.scroll;
      if (top !== scroll.top) {
        scroll.direction = Math.sign(top - scroll.top);
        scroll.top = top;
      }
      const offset = index % reactionPageSize;
      const start = index - offset;
      const ids = new Set();
      const collect = first => {
        const end = Math.min(length, first + reactionPageSize);
        for (let i = first; i < end; i++) {
          const original = originalAt(i);
          if (original) ids.add(original);
        }
      };
      collect(start);
      if (scroll.direction < 0 && offset < edgeRows && start > 0) collect(start - reactionPageSize);
      if (scroll.direction > 0 && offset >= reactionPageSize - edgeRows) collect(start + reactionPageSize);
      return Array.from(ids);
    }
    return { owner: timeline, pageFor };
  }, [timeline, bindToDocument]);
  useLayoutEffect(() => listenToReactionTimeline(timeline,
    (ids, live) => dispatch(retainReactionPosts(timeline, ids, live ? 'live' : 'page')),
    () => releaseReactionTimeline(timeline),
  ), [dispatch, timeline]);

  useLayoutEffect(() => {
    const before = previous.current?.timeline === timeline ? previous.current : null;
    const scroll = before && before.bindToDocument === bindToDocument ? before.scroll : { top: 0, direction: 0 };
    previous.current = { timeline, statusIds, featuredStatusIds, bindToDocument, scroll };
    dispatch((dispatch, getState) => {
      const state = getState();
      const feed = state.getIn(['timelines', timeline]);
      const ids = [];
      const collect = (items, prior) => {
        if (!items || items === prior) return;
        const seen = prior?.toSet();
        for (const id of items) {
          const status = state.getIn(['statuses', id]);
          if (status && !seen?.has(id)) ids.push(status.get('reblog') || id);
        }
      };
      // Mounted timelines receive future pages directly. Bookmarks and favourites use separate lists.
      if (!before || !feed) collect(statusIds, before?.statusIds);
      if (!before) collect(feed?.get('pendingItems'));
      collect(featuredStatusIds, before?.featuredStatusIds);
      if (ids.length) dispatch(retainReactionPosts(timeline, ids));
    });
  }, [dispatch, timeline, statusIds, featuredStatusIds, bindToDocument]);

  return <ReactionTimelineContext.Provider value={list}>{children}</ReactionTimelineContext.Provider>;
}
