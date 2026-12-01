import { createContext, useContext, useEffect, useMemo, useRef } from 'react';
import { useDispatch, useSelector } from 'react-redux';

import api from '@/mastodon/api';
import { getAccessToken } from '@/mastodon/initial_state';
import { connectStream, getWxwUserStreamSession, sendWxwReactionFrame } from '@/mastodon/stream';

import { confirmReaction, reactionRead } from './wxw_reaction_reads';
import { deferOwnReaction, localReactionName, reactionGroupKey, selectReactionRows } from './wxw_reaction_state';
import { createReactionSubscriptions, maxReactionSubscriptions } from './wxw_reaction_subscriptions';

const root = '/api/v1/wxw/statuses';
export const reactionsPath = (id) => `${root}/${id}/reactions`;
export const reactionPath = (id, key) => `${reactionsPath(id)}/${encodeURIComponent(key)}`;
export function reactionAccountsPath(id, name, merged, bytes) {
  if (merged && bytes) return reactionPath(id, name.split('@', 1)[0]) + '/accounts?merged=true&bytes=' + bytes;
  return reactionPath(id, name) + (merged ? '/accounts?merged=true' : '/accounts');
}
const watches = new Map();
const visibleWatches = new Map();
const postsByOwner = new Map();
const multiColumnLimit = 1000;
const singleColumnRecoveryThreshold = 1500;
export const ReactionTimelineContext = createContext(null);
const subscriptions = createReactionSubscriptions(sendWxwReactionFrame, forget, () => visibleWatches.keys());
const accountPreviews = new Map();
const queued = new Map();
const writing = new Set();
let timer;
let polling;
let stopTimer;
let onForeground;
let connected = false;
let stopStream;

function clearAccountPreviews(id) {
  for (const [path, entry] of accountPreviews) {
    if (entry.id === id) accountPreviews.delete(path);
  }
}

function unavailable(dispatch, id) {
  clearAccountPreviews(id);
  dispatch({ type: 'WXW_REACTION_UNAVAILABLE', id });
}

function invalidateAccountPreview(id, name) {
  accountPreviews.delete(reactionAccountsPath(id, name));
  accountPreviews.delete(reactionAccountsPath(id, name.split('@', 1)[0], true));
  if (name.includes('@') && (watches.get(id)?.hasPreviews || visibleWatches.get(id)?.hasPreviews)) {
    for (const [path, entry] of accountPreviews) {
      if (entry.id === id && entry.members?.has(name)) accountPreviews.delete(path);
    }
  }
}

function invalidateOwnPreviews(id, before, after) {
  if (before === undefined) clearAccountPreviews(id);
  else if (before !== after) {
    if (before) invalidateAccountPreview(id, before);
    if (after) invalidateAccountPreview(id, after);
  }
}

function applyOwn(dispatch, id, before, own, image, receipt) {
  invalidateOwnPreviews(id, before, own);
  dispatch({ type: 'WXW_REACTION_PERSONAL_CHANGED', id, own, revision: confirmReaction(id, own, receipt), image, ...receipt });
}

export function receiveOwnReaction(id, own, receipt) {
  return (dispatch, getState) => {
    const state = getState();
    const status = state.getIn(['statuses', id]);
    const last = status?.get('wxw_own_seq');
    if (last && receipt?.seq && BigInt(receipt.seq) < BigInt(last)) {
      dispatch({ type: 'WXW_REACTION_UPDATE', id, ...receipt });
      return;
    }
    const emoji = own && state.emojis?.custom?.[own];
    const image = emoji && { url: emoji.url, static_url: emoji.static_url };
    applyOwn(status ? dispatch : deferOwnReaction, id, status?.get('wxw_own_reaction'), own, image, receipt);
  };
}

export function fetchReactionAccounts(id, name, merged = false, bytes) {
  return (dispatch, getState) => {
    const watch = watches.get(id) ?? visibleWatches.get(id);
    if (watch?.denied) return Promise.resolve(null);
    if (watch) watch.hasPreviews = true;
    const live = Boolean(watch && connected && subscriptions.hasSent(id));
    const rows = getState().getIn(['statuses', id, 'wxw_reactions']);
    const source = rows?.find(row => row.get('name') === name);
    const group = reactionGroupKey(name, bytes);
    const members = merged && rows?.filter(row => reactionGroupKey(row.get('name'), row.get('bytes'), row.get('reactable')) === group);
    const count = members ? members.map(row => row.get('name') + ':' + row.get('count')).join(',') : source?.get('count');
    const path = reactionAccountsPath(id, name, merged, bytes);
    const cached = accountPreviews.get(path);
    if (cached && cached.live === live && cached.count === count && (live || cached.until > Date.now())) return cached.request;

    const entry = { id, live, count, until: Infinity, members: members && new Set(members.map(row => row.get('name'))) };
    entry.request = api().get(path, { params: { limit: 10 } })
      .then(({ data }) => {
        if (accountPreviews.get(path) === entry) {
          entry.until = Date.now() + 15000;
        }
        return watch?.denied ? null : data;
      })
      .catch(error => {
        if (accountPreviews.get(path) === entry) accountPreviews.delete(path);
        throw error;
      });
    if (!cached && accountPreviews.size >= 150) accountPreviews.delete(accountPreviews.keys().next().value);
    accountPreviews.set(path, entry);
    return entry.request;
  };
}

function applySnapshot(dispatch, id, snapshot, personal) {
  dispatch({ type: 'WXW_REACTION_SNAPSHOT', id, snapshot, personal, read: reactionRead(snapshot.reactions, id) });
}

function schedule(id, refresh = false) {
  const watch = visibleWatches.get(id);
  if (!watch || watch.denied || watch.fetching || document.hidden) return;
  queued.set(id, refresh || queued.get(id) === true);
  timer ??= setTimeout(() => watch.dispatch(flush), 100);
}

async function flush(dispatch, getState) {
  timer = undefined;
  if (document.hidden) {
    queued.clear();
    return;
  }
  const pending = new Map(Array.from(queued).slice(0, 100));
  for (const id of pending.keys()) queued.delete(id);
  if (queued.size) timer = setTimeout(() => dispatch(flush), 0);
  const state = getState();
  const ids = Array.from(pending.keys()).filter(id => (!connected && pending.get(id)) || missingSnapshot(state, id));
  if (!ids.length) return;
  const batch = ids.map(id => visibleWatches.get(id));
  for (const watch of batch) if (watch) watch.fetching = true;
  try {
    const { data } = ids.length === 1
      ? await api().get(reactionsPath(ids[0]))
      : await api().post(root + '/reactions', ids);
    ids.forEach((id, i) => {
      if (!batch[i] || batch[i].denied || visibleWatches.get(id) !== batch[i]) return;
      clearTimeout(batch[i].retry);
      batch[i].retry = undefined;
      batch[i].retryDelay = 1000;
      const snapshot = ids.length === 1 ? data : data[id];
      if (snapshot) applySnapshot(batch[i].dispatch, id, snapshot, Boolean(getAccessToken()));
      else unavailable(batch[i].dispatch, id);
    });
  } catch (error) {
    if (ids.length === 1 && error.response?.status === 404 && batch[0] && visibleWatches.get(ids[0]) === batch[0]) {
      unavailable(batch[0].dispatch, ids[0]);
    } else if (!error.response || error.response.status >= 500 || error.response.status === 429) {
      ids.forEach((id, i) => {
        const watch = batch[i];
        if (!watch || visibleWatches.get(id) !== watch || watch.retry) return;
        watch.retry = setTimeout(() => { watch.retry = undefined; schedule(id, pending.get(id)); }, watch.retryDelay);
        watch.retryDelay = Math.min(watch.retryDelay * 2, 30000);
      });
    }
  } finally {
    for (const watch of batch) if (watch) watch.fetching = false;
  }
}

function refreshDisconnected() {
  if (!connected) visibleWatches.forEach((_, id) => schedule(id, true));
}

function missingSnapshot(state, id) {
  // A shared timeline carries complete counts without the viewer's selection.
  return !state.hasIn(['statuses', id, 'wxw_reactions']);
}

function stopIfIdle() {
  if (watches.size || visibleWatches.size || polling === undefined || stopTimer !== undefined) return;
  stopTimer = setTimeout(() => {
    stopTimer = undefined;
    subscriptions.flush();
    clearInterval(polling);
    polling = undefined;
    window.removeEventListener('focus', onForeground);
    document.removeEventListener('visibilitychange', onForeground);
    stopStream?.();
    stopStream = undefined;
  }, 100);
}

function forget(id) {
  const watch = watches.get(id);
  if (!watch) return;
  if (watch.hasPreviews) clearAccountPreviews(id);
  watches.delete(id);
  for (const owner of watch.owners) {
    const posts = postsByOwner.get(owner);
    posts.delete(id);
    if (!posts.size) postsByOwner.delete(owner);
  }
  watch.owners.clear();
  if (connected) subscriptions.unsubscribe(id);
  stopIfIdle();
}

export function releaseReactionTimeline(owner) {
  const posts = postsByOwner.get(owner);
  if (!posts) return;
  postsByOwner.delete(owner);
  for (const id of posts) {
    const watch = watches.get(id);
    watch.owners.delete(owner);
    if (!watch.owners.size) forget(id);
  }
}

function startStream(dispatch, getState) {
  clearTimeout(stopTimer);
  stopTimer = undefined;
  if (polling !== undefined) return;
  onForeground = () => {
    if (document.hidden) return;
    const state = getState();
    for (const [id, watch] of visibleWatches) {
      for (const view of watch.views) {
        if (view.restoreOnForeground) restoreVisiblePosts(id, watch, view, state);
      }
      if (!connected || missingSnapshot(state, id)) schedule(id, !connected);
    }
  };
  window.addEventListener('focus', onForeground);
  document.addEventListener('visibilitychange', onForeground);
  polling = setInterval(refreshDisconnected, 30000);
  if (!getAccessToken() || !getState().getIn(['meta', 'streaming_api_base_url'])?.startsWith('ws')) return;
  stopStream = dispatch(connectStream('wxw:reactions', {}, () => ({
    onConnect() {
      connected = true;
      accountPreviews.clear();
      for (const [id, watch] of watches) {
        watch.denied = false;
        subscriptions.subscribe(id);
      }
      for (const [id, watch] of visibleWatches) {
        watch.denied = false;
        clearTimeout(watch.retry);
        watch.retry = undefined;
        if (!watches.has(id)) {
          for (const view of watch.views) {
            if (document.hidden) view.restoreOnForeground = true;
            else dispatch(retainReactionPosts(view.owner, [id], 'live'));
          }
        }
      }
      queueMicrotask(subscriptions.flush);
    },
    onDisconnect() {
      connected = false;
      accountPreviews.clear();
      subscriptions.reset();
      while (watches.size > maxReactionSubscriptions) forget(watches.keys().next().value);
    },
    onReceive({ stream, event, payload }) {
      const id = stream[1];
      const watch = watches.get(id);
      if (!watch) return;
      if (event === 'update') {
        const { reactions, seq } = JSON.parse(payload);
        for (const { name } of reactions) invalidateAccountPreview(id, name);
        dispatch({ type: 'WXW_REACTION_UPDATE', id, reactions, seq });
      } else if (event === 'unavailable') {
        watch.denied = true;
        queued.delete(id);
        unavailable(dispatch, id);
      }
    },
  })));
}

function trimColumn(posts, ids) {
  const incoming = new Set(ids);
  for (const id of posts) {
    if (watches.size <= multiColumnLimit) return;
    if (!visibleWatches.has(id) && !incoming.has(id) && watches.get(id).owners.size === 1) forget(id);
  }
}

function trimToSocketLimit(ids) {
  const incoming = new Set(ids);
  for (const id of watches.keys()) {
    if (watches.size <= maxReactionSubscriptions) break;
    if (!visibleWatches.has(id) && !incoming.has(id)) forget(id);
  }
}

function watchFor(id, dispatch) {
  return watches.get(id) ?? visibleWatches.get(id) ?? { owners: new Set(), dispatch, retryDelay: 1000 };
}

export function retainReactionPosts(owner, ids, source = 'page') {
  return (dispatch, getState) => {
    if (!ids.length) return;
    const posts = postsByOwner.get(owner) ?? new Set();
    postsByOwner.set(owner, posts);
    let added = false;
    for (const id of ids) {
      if (posts.has(id)) continue;
      const watch = watchFor(id, dispatch);
      if (!watches.has(id)) {
        watches.set(id, watch);
        if (connected) subscriptions.subscribe(id);
        added = true;
      }
      watch.owners.add(owner);
      posts.add(id);
    }
    if (connected && source === 'restore') subscriptions.protectPage(ids, added);
    if (!added) return;
    const trim = watches.size > multiColumnLimit && getState().getIn(['meta', 'layout']) === 'multi-column';
    if (trim) trimColumn(posts, ids);
    if (watches.size > maxReactionSubscriptions && (trim || !connected)) trimToSocketLimit(ids);
    if (!connected) {
      while (watches.size > maxReactionSubscriptions) forget(watches.keys().next().value);
    }
    startStream(dispatch, getState);
    if (connected && source === 'page') queueMicrotask(subscriptions.flush);
  };
}

function restoreVisiblePosts(id, watch, view, state) {
  view.restoreOnForeground = false;
  const { owner, pageFor, anchor } = view;
  const missing = !watch.owners.has(owner);
  const threshold = state.getIn(['meta', 'layout']) === 'multi-column' ? multiColumnLimit : singleColumnRecoveryThreshold;
  if (pageFor && (missing || watches.size >= threshold)) {
    watch.dispatch(retainReactionPosts(owner, pageFor(id, anchor, state), 'restore'));
  } else if (missing) watch.dispatch(retainReactionPosts(owner, [id], 'live'));
}

function observeVisible(id, owner, pageFor, anchor) {
  return (dispatch, getState) => {
    // Retained subscriptions can expire while the virtual list still has this post.
    const watch = watchFor(id, dispatch);
    const view = { owner, pageFor, anchor, restoreOnForeground: document.hidden };
    (watch.views ??= new Set()).add(view);
    visibleWatches.set(id, watch);
    const state = getState();
    if (!view.restoreOnForeground) restoreVisiblePosts(id, watch, view, state);
    startStream(dispatch, getState);
    if (missingSnapshot(state, id)) schedule(id);
    return () => {
      watch.views.delete(view);
      if (watch.views.size) return;
      visibleWatches.delete(id);
      queued.delete(id);
      clearTimeout(watch.retry);
      watch.retry = undefined;
      stopIfIdle();
    };
  };
}

export function useStatusReactions(id, detailed) {
  const dispatch = useDispatch();
  const timeline = useContext(ReactionTimelineContext);
  const owner = useMemo(() => timeline?.owner ?? timeline ?? { id }, [timeline, id]);
  const anchor = useRef(null);
  const rows = useSelector(state => selectReactionRows(state, id));
  useEffect(() => {
    // StatusList registers its entire page, including rows outside the virtual list.
    if (typeof owner === 'string') return undefined;
    dispatch(retainReactionPosts(owner, [id], 'live'));
    return () => { if (!timeline) releaseReactionTimeline(owner); };
  }, [dispatch, id, owner, timeline]);
  useEffect(() => {
    const node = anchor.current;
    const register = () => dispatch(observeVisible(id, owner, timeline?.pageFor, node));
    if (detailed || !window.IntersectionObserver) return register();
    let release;
    let observing = true;
    const observer = new IntersectionObserver(entries => {
      if (!observing) return;
      if (entries.at(-1).isIntersecting) release ??= register();
      else {
        release?.();
        release = undefined;
      }
    }, { rootMargin: '200px' });
    observer.observe(node.parentElement);
    return () => {
      observing = false;
      observer.disconnect();
      release?.();
    };
  }, [dispatch, id, owner, timeline, detailed]);
  return [rows, anchor];
}

export function updateReaction(id, choice, remove) {
  return async (dispatch, getState) => {
    let name = choice && localReactionName(choice);
    if (writing.has(id) || (!remove && getState().getIn(['statuses', id, 'wxw_own_reaction']) === name)) return false;
    writing.add(id);
    try {
      if (remove && !name) {
        name = getState().getIn(['statuses', id, 'wxw_own_reaction']);
        if (!name) {
          const { data } = await api().get(reactionsPath(id));
          applySnapshot(dispatch, id, data, true);
          name = getState().getIn(['statuses', id, 'wxw_own_reaction']);
          if (!name) return false;
        }
      }

      const local = choice && getState().emojis?.custom?.[name];
      const pending = remove ? null : { name, url: local?.url ?? choice.url, static_url: local?.static_url ?? choice.static_url };
      dispatch({ type: 'WXW_REACTION_PENDING', id, choice: pending });
      const session = getWxwUserStreamSession();
      const path = reactionPath(id, remove ? name : choice.sourceName ?? choice.name);
      if (remove) await api().delete(path);
      else await api().put(path);

      if (!getState().hasIn(['statuses', id, 'wxw_pending'])) return true;
      const before = getState().getIn(['statuses', id, 'wxw_own_reaction']);
      if (!remove || before === name) applyOwn(dispatch, id, before, remove ? null : name);
      if (!session || session !== getWxwUserStreamSession()) {
        const { data } = await api().get(reactionsPath(id));
        applySnapshot(dispatch, id, data, true);
      }
      return true;
    } finally {
      writing.delete(id);
      dispatch({ type: 'WXW_REACTION_PENDING', id });
    }
  };
}
