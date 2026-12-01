import { createSelector } from '@reduxjs/toolkit';
import { fromJS, List, Map as ImmutableMap } from 'immutable';

import { maxReactionSubscriptions } from './wxw_reaction_subscriptions';

// The user stream may deliver a choice before the timeline imports its post.
let deferredOwn = [];

export function deferOwnReaction(action) {
  if (deferredOwn.length === maxReactionSubscriptions) deferredOwn.shift();
  deferredOwn.push(action);
}

export function applyDeferredOwnReactions(statuses, dispatch) {
  if (!deferredOwn.length) return;
  const ids = new Set(statuses.map(status => status.id));
  const ready = deferredOwn.filter(action => ids.has(action.id));
  if (!ready.length) return;
  deferredOwn = deferredOwn.filter(action => !ids.has(action.id));
  ready.forEach(action => dispatch(action));
}

function displayedCount(base, change, projected) {
  if (projected === undefined) return base + change;
  return change > 0 ? Math.max(base, projected) : Math.min(base, projected);
}

// Until the write is confirmed, a public snapshot may fall on either side of it.
function moveOwnVote(status, after, image) {
  let next = status.get('wxw_own_adjustments', ImmutableMap());
  const before = status.get('wxw_own_reaction');
  if (before === after) return next;
  for (const [name, amount] of [[before, -1], [after, 1]]) {
    if (!name) continue;
    const base = status.get('wxw_reactions')?.find(row => row.get('name') === name)?.get('count') ?? 0;
    const change = displayedCount(base, next.getIn([name, 'change'], 0), next.getIn([name, 'projected'])) - base + amount;
    if (!change) {
      next = next.delete(name);
      continue;
    }
    let entry = next.get(name, ImmutableMap()).delete('projected').set('change', change);
    if (name === after && image) entry = entry.merge(image.filter((value, key) => value && (key === 'url' || key === 'static_url')));
    next = next.set(name, entry);
  }
  return next;
}

function setPending(status, choice) {
  const adjustments = moveOwnVote(status, choice?.get('name') ?? null, choice).map((entry, name) => {
    const count = status.get('wxw_reactions')?.find(row => row.get('name') === name)?.get('count') ?? 0;
    return entry.set('projected', Math.max(0, count + entry.get('change')));
  });
  return status.set('wxw_pending', ImmutableMap({ choice, adjustments }));
}

export const selectReactionRows = createSelector(
  [
    (state, id) => state.getIn(['statuses', id, 'wxw_reactions']),
    (state, id) => state.getIn(['statuses', id, 'wxw_own_reaction']),
    (state, id) => state.getIn(['statuses', id, 'wxw_pending']),
    (state, id) => state.getIn(['statuses', id, 'wxw_own_adjustments']),
    (state, id) => !state.getIn(['statuses', id, 'wxw_reactions']) && state.getIn(['statuses', id, 'wxw_reaction_updates']),
  ],
  (snapshot, own, pending, confirmed, earlyUpdates) => {
    const rows = snapshot?.toJS() ?? (earlyUpdates ? earlyUpdates.valueSeq().map(entry => entry.get('row').toJS()).toArray() : []);
    const selected = pending ? pending.getIn(['choice', 'name']) : own;
    const adjustments = pending ? pending.get('adjustments') : confirmed;
    adjustments?.forEach((entry, name) => {
      const { change, projected, ...image } = entry.toJS();
      const row = rows.find(item => item.name === name);
      const base = row?.count ?? 0;
      const count = displayedCount(base, change, projected);
      if (row) Object.assign(row, image, { count });
      else if (count > 0) rows.push({ name, count, ...image });
    });
    return rows.filter(row => row.count > 0).map(row => ({ ...row, me: row.name === selected }));
  },
);

export const hasReactionRow = rows => rows.some(row => row.name !== '❤️');
export const isRemoteReaction = row => (row.sourceName ?? row.name).includes('@');
export const localReactionName = row => row.reactable ? row.name.split('@', 1)[0] : row.name;

export function reactionGroupKey(name, bytes, reactable) {
  const at = name.indexOf('@');
  if (at < 0) return name;
  const shortcode = name.slice(0, at);
  if (reactable) return shortcode;
  return Number.isSafeInteger(bytes) && bytes > 0 ? shortcode + ':' + bytes : name;
}

export const reactionRowKey = row => row.groupKey ?? row.name;

export function mergeReactionRows(rows, labels) {
  if (!rows.some(row => row.reactable || (row.bytes > 0 && isRemoteReaction(row)))) return rows;
  const groups = new Map();
  for (const row of rows) {
    const key = reactionGroupKey(row.name, row.bytes, row.reactable);
    const previous = groups.get(key);
    if (key === row.name && !previous) {
      groups.set(key, row);
      continue;
    }
    const remoteOnly = !row.reactable && key !== row.name;
    const representative = key === row.name ? row : previous ?? row;
    groups.set(key, {
      ...representative,
      name: remoteOnly ? representative.name : key,
      ...(remoteOnly && { groupKey: key, label: labels?.get(key) ?? representative.name }),
      sourceName: representative.sourceName ?? representative.name,
      merged: true,
      me: Boolean(row.me || previous?.me),
      count: row.count + (previous?.count ?? 0),
    });
  }
  return Array.from(groups.values());
}

function takeReactionRows(rows, previousNames, mode, limit) {
  const remaining = new Map(rows.map(row => [reactionRowKey(row), row]));
  let visible = [];

  for (const name of previousNames) {
    if (visible.length === limit) break;
    const row = remaining.get(name);
    if (row) {
      visible.push(row);
      remaining.delete(name);
    }
  }

  if (visible.length < limit && remaining.size) {
    const candidates = Array.from(remaining.values());
    if (mode !== 'arrival') {
      candidates.sort((a, b) => b.count - a.count);
    }
    visible = visible.concat(candidates.slice(0, limit - visible.length));
  }

  return visible;
}

export function visibleReactionRows(rows, previousNames, mode, limit, ownWithinLimit = false) {
  let visible;
  if (mode === 'available') {
    visible = takeReactionRows(rows.filter(row => !isRemoteReaction(row)), previousNames, mode, limit);
    if (visible.length < limit) {
      visible = visible.concat(takeReactionRows(rows.filter(isRemoteReaction), previousNames, mode, limit - visible.length));
    }
  } else {
    visible = takeReactionRows(rows, previousNames, mode, limit);
  }
  const own = rows.length > limit && rows.find(row => row.me);
  if (own && !visible.includes(own)) {
    if (ownWithinLimit) visible.pop();
    visible.push(own);
  }
  return visible;
}

function selectOwn(status, name, plain = false) {
  status = plain ? status.set('wxw_legacy_favourite', true) : status.delete('wxw_legacy_favourite');
  return status.set('wxw_own_reaction', name).set('favourited', plain || name !== null);
}

const reactionFields = ['wxw_reactions', 'wxw_reaction_seq', 'wxw_legacy_favourite', 'wxw_own_reaction', 'wxw_own_seq', 'wxw_own_revision', 'wxw_own_adjustments', 'wxw_pending', 'wxw_reaction_updates'];

function applyCounts(status, changes) {
  const current = status.get('wxw_reactions');
  const baseline = status.get('wxw_reaction_seq');
  let rows;
  let updates = status.get('wxw_reaction_updates', ImmutableMap());
  for (const [change, seq] of changes) {
    const { name, count, url, static_url } = change;
    if (!Number.isSafeInteger(count) || count < 0) continue;
    const last = updates.getIn([name, 'seq']) ?? baseline;
    if (last && (!seq || BigInt(seq) <= BigInt(last))) continue;
    if (seq) updates = updates.set(name, ImmutableMap({ seq, row: fromJS(change) }));
    if (!current) continue;
    rows ??= new Map(current.map(row => [row.get('name'), row]));
    if (!status.hasIn(['wxw_own_adjustments', name, 'projected'])) status = status.deleteIn(['wxw_own_adjustments', name]);
    const before = rows.get(name);
    if (!count) rows.delete(name);
    else {
      let row = (before ?? ImmutableMap({ name })).set('count', count);
      row = Number.isSafeInteger(change.bytes) && change.bytes > 0 ? row.set('bytes', change.bytes) : row.delete('bytes');
      row = typeof change.reactable === 'boolean' ? row.set('reactable', change.reactable) : row.delete('reactable');
      if (url) row = row.set('url', url);
      else if (seq) row = row.delete('url');
      if (static_url) row = row.set('static_url', static_url);
      else if (seq) row = row.delete('static_url');
      rows.set(name, row);
    }
  }
  if (updates.size) status = status.set('wxw_reaction_updates', updates);
  if (!rows) return status;
  return status.set('wxw_reactions', List(rows.values()));
}

function mergeSnapshot(status, rows, seq, legacy, personal, read, previous = status) {
  const prior = previous?.get('wxw_reactions');
  const last = previous?.get('wxw_reaction_seq');
  if (last && (!seq || BigInt(seq) < BigInt(last))) return status;

  const mine = rows.find(row => row.get('me'))?.get('name') ?? null;
  const revision = previous?.get('wxw_own_revision', 0) ?? 0;
  const choice = read?.choice;
  const newChoice = choice && choice.revision > revision ? choice : undefined;
  const confirmed = newChoice ? newChoice.own : previous?.get('wxw_own_reaction');
  const confirmedPlain = !!(newChoice ? newChoice.legacy_favourite : previous?.get('wxw_legacy_favourite'));
  const changedDuringRead = choice || revision > (read?.start ?? 0);
  const ownSeq = newChoice ? newChoice.seq : previous?.get('wxw_own_seq');
  const preserveChoice = ownSeq ? !seq || BigInt(seq) < BigInt(ownSeq) : changedDuringRead && (confirmed !== mine || confirmedPlain !== !!legacy);
  const protect = personal ? preserveChoice :
    previous?.get('wxw_own_adjustments')?.size || previous?.getIn(['wxw_pending', 'adjustments'])?.size;

  if (prior && protect) {
    if (newChoice) {
      status = reduceReactionStatus(status, { type: 'WXW_REACTION_PERSONAL_CHANGED', ...newChoice });
    }
    // A late read can still refresh votes unrelated to the viewer's change.
    const protectedNames = new Set([mine, confirmed, ...status.get('wxw_own_adjustments', ImmutableMap()).keys(), ...status.getIn(['wxw_pending', 'adjustments'], ImmutableMap()).keys()]);
    const counts = new Map(prior.map(row => [row.get('name'), { name: row.get('name'), count: 0 }]));
    rows.forEach(row => counts.set(row.get('name'), row.toJS()));
    return applyCounts(status, Array.from(counts.values()).filter(row => !protectedNames.has(row.name)).map(row => [row, seq]));
  }

  const updates = previous?.get('wxw_reaction_updates');
  status = status.set('wxw_reactions', rows).delete('wxw_reaction_updates').delete('wxw_own_adjustments');
  if (seq) status = status.set('wxw_reaction_seq', seq);
  if (personal) {
    status = selectOwn(status, mine, legacy);
    if (seq) status = status.set('wxw_own_seq', seq);
    // The first REST result can arrive after a personal event for an unloaded post.
    if (preserveChoice && confirmed !== undefined) {
      if (ownSeq && !newChoice) status = selectOwn(status, confirmed, confirmedPlain).set('wxw_own_seq', ownSeq);
      else status = reduceReactionStatus(status, { type: 'WXW_REACTION_PERSONAL_CHANGED', ...newChoice, own: confirmed, legacy_favourite: confirmedPlain, revision: Math.max(revision, choice?.revision ?? 0) });
    }
  }
  if (status.has('wxw_pending')) status = setPending(status, status.getIn(['wxw_pending', 'choice']));
  return updates ? applyCounts(status, updates.valueSeq().map(entry => [entry.get('row').toJS(), entry.get('seq')])) : status;
}

export function importReactionStatus(previous, status, read) {
  const rows = status.get('wxw_reactions');
  const seq = status.get('wxw_reaction_seq');
  const legacy = status.get('wxw_legacy_favourite');
  const personal = status.has('favourited');
  // The reducer can receive an unpersonalized status from a shared timeline.
  for (const field of reactionFields) {
    if (previous?.has(field)) status = status.set(field, previous.get(field));
    else status = status.delete(field);
  }
  const knownOwn = previous?.get('wxw_own_reaction');
  if (knownOwn !== undefined) {
    const plain = previous.get('wxw_legacy_favourite', false);
    if (List.isList(rows) || !personal || status.get('favourited') === (plain || knownOwn !== null)) status = selectOwn(status, knownOwn, plain);
    else status = status.deleteAll(['wxw_own_reaction', 'wxw_legacy_favourite']);
  }
  return List.isList(rows) ? mergeSnapshot(status, rows, seq, legacy, personal, read, previous) : status;
}

export function reduceReactionStatus(status, action) {
  switch (action.type) {
    case 'WXW_REACTION_UPDATE':
      return applyCounts(status, action.reactions.map(row => [row, action.seq]));
    case 'WXW_REACTION_SNAPSHOT': {
      const { reactions, seq, legacy_favourite } = action.snapshot;
      return mergeSnapshot(status, fromJS(reactions), seq, legacy_favourite, action.personal, action.read);
    }
    case 'WXW_REACTION_PENDING':
      return action.choice === undefined ? status.delete('wxw_pending') : setPending(status, fromJS(action.choice));
    case 'WXW_REACTION_PERSONAL_CHANGED': {
      if (action.seq && action.reactions) {
        status = applyCounts(status, action.reactions.map(row => [row, action.seq]));
        const last = status.get('wxw_own_seq');
        if (last && BigInt(action.seq) < BigInt(last)) return status;
        const pending = status.get('wxw_pending');
        const keepPending = pending && action.own === status.get('wxw_own_reaction') && action.own !== (pending.getIn(['choice', 'name']) ?? null);
        // The private snapshot includes this write. A newer public count already includes it too.
        if (!keepPending) status = status.delete('wxw_pending');
        status = selectOwn(status.delete('wxw_own_adjustments'), action.own, action.legacy_favourite);
        return status.set('wxw_own_seq', action.seq).set('wxw_own_revision', action.revision);
      }
      if (action.revision) status = status.set('wxw_own_revision', action.revision);
      const pending = status.get('wxw_pending');
      if (!pending && status.get('wxw_own_reaction') === action.own && !!status.get('wxw_legacy_favourite') === !!action.legacy_favourite) return status;
      const adjustments = pending && (pending.getIn(['choice', 'name']) ?? null) === action.own
        ? pending.get('adjustments')
        : moveOwnVote(status, action.own, fromJS(action.image));
      status = selectOwn(status.deleteAll(['wxw_pending', 'wxw_own_seq']), action.own, action.legacy_favourite);
      return adjustments.size ? status.set('wxw_own_adjustments', adjustments) : status.delete('wxw_own_adjustments');
    }
    case 'WXW_REACTION_UNAVAILABLE':
      return status.deleteAll(reactionFields);
    default:
      return status;
  }
}
