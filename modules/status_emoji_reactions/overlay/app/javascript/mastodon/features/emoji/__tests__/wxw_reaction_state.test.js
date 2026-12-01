import { fromJS } from 'immutable';
import { describe, expect, it } from 'vitest';

import { importFetchedStatuses } from '@/mastodon/actions/importer';
import api from '@/mastodon/api';
import statusesReducer from '@/mastodon/reducers/statuses';

import { visibleRecentReactions } from '../wxw_reaction_categories';
import { confirmReaction, reactionRead } from '../wxw_reaction_reads';
import { hasReactionRow, importReactionStatus, mergeReactionRows, reduceReactionStatus, selectReactionRows, visibleReactionRows } from '../wxw_reaction_state';
import { receiveOwnReaction } from '../wxw_reaction_store';

const snapshot = (count, mine = false) => ({
  reactions: count ? [{ name: '❤️', count, ...(mine && { me: true }) }] : [],
});
const initial = () => importReactionStatus(undefined, fromJS({ id: '1', favourites_count: 20, favourited: true, wxw_reactions: snapshot(2, true).reactions }));
const update = (state, reactions, seq) => reduceReactionStatus(state, { type: 'WXW_REACTION_UPDATE', reactions, seq });

it('shows native and currently listed custom emoji in recents, including palette-only entries', () => {
  const recent = ['quiet', '🎉', 'tray_cat', 'cat@peer.test', 'cat'].map(name => ({ name }));
  const catalog = { cat: { url: '/cat.png' } };
  expect(visibleRecentReactions(recent, catalog, [{ name: 'tray_cat' }]).map(row => row.name)).toEqual(['🎉', 'tray_cat', 'cat']);
  expect(visibleRecentReactions(recent, catalog, undefined).map(row => row.name)).toEqual(['🎉', 'cat']);
});

it('replays user events on the imported original and lets newer public counts and personal snapshots win independently', () => {
  const id = '12345';
  let state = fromJS({ statuses: {} });
  const dispatch = action => {
    if (typeof action === 'function') return action(dispatch, () => state);
    state = state.update('statuses', records => statusesReducer(records, action));
  };
  const post = { id, account: { id: '9', acct: 'author@peer', username: 'author' }, content: 'post', media_attachments: [], tagged_collections: [] };
  const receipt = (own, seq, count) => dispatch(receiveOwnReaction(id, own, { seq, reactions: [{ name: '🎉', count }] }));
  receipt('🎉', '25', 2);
  receipt(null, '22', 0);
  expect(state.hasIn(['statuses', id])).toBe(false);
  dispatch(importFetchedStatuses([{ ...post, id: '67890', reblog: { ...post, wxw_reactions: [{ name: '🎉', count: 4 }], wxw_reaction_seq: '30' } }]));
  expect(selectReactionRows(state, id)).toEqual([{ name: '🎉', count: 4, me: true }]);
  expect(state.getIn(['statuses', id, 'favourited'])).toBe(true);
  expect(state.hasIn(['statuses', '67890', 'wxw_own_reaction'])).toBe(false);

  receipt(null, '35', 3);
  dispatch(importFetchedStatuses([{ ...post, wxw_reactions: [{ name: '🎉', count: 4 }], wxw_reaction_seq: '30' }]));
  expect(selectReactionRows(state, id)).toEqual([{ name: '🎉', count: 3, me: false }]);
  expect(state.getIn(['statuses', id, 'favourited'])).toBe(false);

  const otherId = '67891';
  dispatch(receiveOwnReaction(otherId, '🎉', { seq: '25', reactions: [{ name: '🎉', count: 1 }] }));
  dispatch(importFetchedStatuses([{ ...post, id: otherId, favourited: false, wxw_reactions: [], wxw_reaction_seq: '40' }]));
  expect(selectReactionRows(state, otherId)).toEqual([]);
  expect(state.getIn(['statuses', otherId, 'favourited'])).toBe(false);
});

describe('best effort reactions', () => {
  it('groups matching origins before ranking or filling the 16 timeline slots', () => {
    const remote = Array.from({ length: 20 }, (_, i) => ({ name: 'cat@peer' + i, count: 2, reactable: true }));
    const locals = Array.from({ length: 16 }, (_, i) => ({ name: 'local' + i, count: 3 }));
    const other = { name: 'cat@different', count: 12 };
    const onlyRemote = mergeReactionRows([...remote, other, ...locals]);
    expect(onlyRemote[0]).toMatchObject({ name: 'cat', sourceName: 'cat@peer0', count: 40 });
    expect(visibleReactionRows(onlyRemote, ['cat'], 'available', 16, true)).toEqual(locals);
    const mine = { name: 'cat', count: 1, me: true };
    for (const sources of [[mine, ...remote], [...remote, mine]]) {
      const grouped = mergeReactionRows([...sources, other, ...locals]);
      expect(grouped).toHaveLength(18);
      expect(grouped[0]).toMatchObject({ name: 'cat', sourceName: 'cat', count: 41, me: true });
      expect(visibleReactionRows(grouped, [], 'count', 16, true)).toEqual([grouped[0], other, ...locals.slice(0, 14)]);
    }
    const ownLast = { name: 'mine', count: 1, me: true };
    expect(visibleReactionRows([...onlyRemote, ownLast], [], 'count', 16, true)).toEqual([onlyRemote[0], other, ...locals.slice(0, 13), ownLast]);
    expect(remote[0]).toEqual({ name: 'cat@peer0', count: 2, reactable: true });
  });

  it('updates reaction eligibility with live counts and ignores stale updates', () => {
    const remote = { name: 'cat@peer.test', count: 2, url: '/cat.gif', bytes: 98, reactable: true };
    const after = update(initial(), [remote], '12');
    expect(after.get('wxw_reactions').last().get('reactable')).toBe(true);
    expect(after.get('wxw_reactions').last().get('bytes')).toBe(98);
    const unknown = update(after, [{ name: remote.name, count: 3, url: '/new.gif' }], '13');
    expect(unknown.get('wxw_reactions').last().has('bytes')).toBe(false);
    expect(unknown.get('wxw_reactions').last().get('url')).toBe('/new.gif');
    expect(unknown.get('wxw_reactions').last().has('reactable')).toBe(false);
    const changed = update(unknown, [{ name: remote.name, count: 3 }], '14');
    expect(changed.get('wxw_reactions').last().has('reactable')).toBe(false);
    expect(changed.get('wxw_reactions').last().has('bytes')).toBe(false);
    expect(changed.get('wxw_reactions').last().has('url')).toBe(false);
    expect(update(changed, [remote], '12')).toEqual(changed);
  });

  it.each([{ reactable: false }, { bytes: 147, url: '/replacement.gif' }])('splits a changed local reaction from the remote roster on the same public frame', localChange => {
    const local = { name: 'cat', count: 2, bytes: 98 };
    const remote = { name: 'cat@peer.test', count: 1, bytes: 98, url: '/cat.gif' };
    const before = update(initial(), [local, { ...remote, reactable: true }], '12');
    const grouped = state => mergeReactionRows(selectReactionRows(fromJS({ statuses: { '1': state } }), '1'))
      .filter(row => row.name.startsWith('cat'));
    expect(grouped(before)).toMatchObject([{ name: 'cat', count: 3 }]);

    const after = update(before, [{ name: 'cat', count: 1, ...localChange }, remote], '13');
    expect(grouped(after)).toMatchObject([
      { name: 'cat', count: 1, ...localChange },
      { name: 'cat@peer.test', count: 1, groupKey: 'cat:98' },
    ]);
    expect(update(after, [{ ...remote, reactable: true }], '12')).toEqual(after);
  });

  it('groups only equal positive remote sizes and shortcodes and preserves local availability priority', () => {
    const rows = [
      { name: 'cat@a', bytes: 40 }, { name: 'cat@b', bytes: 40 }, { name: 'fox@b', bytes: 40 },
      { name: 'cat@c', bytes: 42 }, { name: 'cat@d', bytes: 0 }, { name: 'cat@e' },
      { name: 'cat', bytes: 55 }, { name: 'cat@matched', bytes: 55, reactable: true },
    ].map(row => ({ count: 1, ...row }));
    const grouped = mergeReactionRows(rows);
    expect(grouped.map(row => [row.name, row.count])).toEqual([
      ['cat@a', 2], ['fox@b', 1], ['cat@c', 1], ['cat@d', 1], ['cat@e', 1], ['cat', 2],
    ]);
    expect(visibleReactionRows(grouped, [], 'available', 2, true).map(row => row.name)).toEqual(['cat', 'cat@a']);
    expect(grouped[0].reactable).toBeUndefined();
  });

  it('orders REST and per-name updates in either direction, including removals and empty snapshots', () => {
    const full = (seq, rows, total) => fromJS({ id: '1', favourites_count: total, wxw_reactions: rows, wxw_reaction_seq: seq });
    const row = (name, count) => ({ name, count });
    const state = importReactionStatus(undefined, full('21', [{ name: 'cat', count: 2 }], 5));
    const old = update(state, [row('cat', 1)], '20');
    expect(old).toEqual(state);
    const changed = update(update(old, [row('cat', 0)], '24'), [row('dog', 1)], '22');
    const middle = importReactionStatus(changed, full('23', [{ name: 'cat', count: 2 }, { name: 'dog', count: 1 }], 6));
    expect(middle.get('favourites_count')).toBe(6);
    expect(middle.get('wxw_reactions').toJS()).toEqual([{ name: 'dog', count: 1 }]);
    expect(update(middle, [row('cat', 2)], '23')).toEqual(middle);
    expect(importReactionStatus(middle, full('20', [], 3))).toEqual(middle.set('favourites_count', 3));
    const next = reduceReactionStatus(middle, { type: 'WXW_REACTION_SNAPSHOT', snapshot: { seq: '25', reactions: [] } });
    expect(next.get('favourites_count')).toBe(6);
    expect(next.has('wxw_reaction_updates')).toBe(false);
    expect(update(next, [row('dog', 1)], '24')).toEqual(next);
  });

  it('ranks a fresh view by popularity or availability and keeps the viewer’s reaction beyond the limit', () => {
    const locals = Array.from({ length: 14 }, (_, i) => ({ name: 'cat_' + i, count: 2 }));
    const unicode = { name: '🍮', count: 1 };
    const remote = { name: 'cat@elsewhere.test', count: 100 };
    const own = { name: 'owl@elsewhere.test', count: 1, me: true };
    const rows = [remote, ...locals, unicode, { name: 'bird@elsewhere.test', count: 20 }, own];
    const visible = visibleReactionRows(rows, [], 'available', 16);
    expect(visible).toEqual([...locals, unicode, remote, own]);
    expect(rows.length - visible.length).toBe(1);
    expect(rows[0]).toBe(remote);
    expect(visibleReactionRows(rows, [], 'count', 16)).toEqual([remote, rows[16], ...locals, own]);
    expect(visibleReactionRows([remote, unicode], [], 'available', 16)).toEqual([unicode, remote]);
    expect(visibleReactionRows(rows, [], 'count', Infinity)).toEqual([remote, rows[16], ...locals, unicode, own]);
    expect(visibleReactionRows(rows, [], 'available', Infinity)).toEqual([...locals, unicode, remote, rows[16], own]);
  });

  it('updates counts in place, fills vacant slots and ranks again when the view is reopened', () => {
    const row = (name, count, me = false) => ({ name, count, me });
    const previous = ['🍮', '🎉', '🎂'];
    const popular = row('cat@remote.test', 80);
    const pudding = row('🍮', 1);
    const party = row('🎉', 12);
    const mine = row('🎂', 2, true);
    const fresh = [popular, party, mine, pudding];
    expect(visibleReactionRows(fresh, previous, 'count', 2)).toEqual([pudding, party, mine]);
    expect(visibleReactionRows(fresh, [], 'count', 2)).toEqual([popular, party, mine]);
    expect(visibleReactionRows([popular, pudding, party], ['🍮', '🎂'], 'count', 2)).toEqual([pudding, popular]);
    expect(visibleReactionRows([popular, pudding, party], ['🍮', '🎂'], 'available', 2)).toEqual([pudding, party]);
    expect(visibleReactionRows([party, mine, popular], previous, 'count', Infinity)).toEqual([party, mine, popular]);
  });

  it('uses arrival order for ties and appends a returning reaction after a withdrawal', () => {
    const changes = [{ name: 'zebra@peer.test', count: 2 }, { name: 'ant', count: 2 }, { name: 'owl', count: 4 }];
    const state = update(initial(), changes);
    const rows = state.get('wxw_reactions').toJS();
    const names = mode => visibleReactionRows(rows, [], mode, Infinity).map(row => row.name);
    expect(names('arrival')).toEqual(['❤️', 'zebra@peer.test', 'ant', 'owl']);
    expect(names('count')).toEqual(['owl', '❤️', 'zebra@peer.test', 'ant']);
    expect(names('auto')).toEqual(names('count'));
    expect(names('available')).toEqual(['owl', '❤️', 'ant', 'zebra@peer.test']);
    const removed = update(state, [{ name: 'ant', count: 0 }]);
    const restored = update(removed, [{ name: 'ant', count: 2 }]);
    expect(restored.get('wxw_reactions').map(row => row.get('name')).toJS()).toEqual(['❤️', 'zebra@peer.test', 'owl', 'ant']);
  });

  it('uses the same row visibility during a pending change and when only hearts remain', () => {
    const before = fromJS({ statuses: { '1': {
      wxw_own_reaction: '❤️', wxw_reactions: [{ name: '❤️', count: 1 }],
    } } });
    const rows = state => selectReactionRows(state, '1');
    expect(hasReactionRow(rows(before))).toBe(false);
    const choose = choice => before.updateIn(['statuses', '1'], status => reduceReactionStatus(status, { type: 'WXW_REACTION_PENDING', choice }));
    const switched = choose({ name: 'cat' });
    expect(rows(switched)).toEqual([{ name: 'cat', count: 1, me: true }]);
    expect(hasReactionRow(rows(switched))).toBe(true);
    expect(hasReactionRow(rows(choose(null)))).toBe(false);
  });

  it('keeps a first vote through both acknowledgements and reconciles only the reported emojis', () => {
    const cat = { name: 'cat', url: '/cat.gif', static_url: '/cat.png' };
    const rows = state => selectReactionRows(fromJS({ statuses: { '1': state } }), '1');
    const own = (state, name) => reduceReactionStatus(state, { type: 'WXW_REACTION_PERSONAL_CHANGED', own: name });
    let state = importReactionStatus(undefined, fromJS({ favourited: false, favourites_count: 2, wxw_reaction_seq: '10', wxw_reactions: [{ name: '🎉', count: 2 }] }));
    state = reduceReactionStatus(state, { type: 'WXW_REACTION_PENDING', choice: cat });
    expect(rows(state)[1]).toEqual({ ...cat, count: 1, me: true });
    state = own(own(state, 'cat'), 'cat');
    expect(rows(state)[1]).toEqual({ ...cat, count: 1, me: true });
    expect(rows(update(state, [{ name: '🎉', count: 3 }], '11'))[1]).toEqual({ ...cat, count: 1, me: true });
    state = update(state, [{ ...cat, count: 4 }], '12');
    expect(rows(state)[1]).toEqual({ ...cat, count: 4, me: true });
    state = own(state, '🎉');
    expect(rows(state)).toEqual([{ name: '🎉', count: 3, me: true }, { ...cat, count: 3, me: false }]);
    state = update(state, [{ ...cat, count: 1 }], '13');
    expect(rows(state)).toEqual([{ name: '🎉', count: 3, me: true }, { ...cat, count: 1, me: false }]);
    state = own(own(state, null), null);
    expect(rows(state)).toEqual([{ name: '🎉', count: 2, me: false }, { ...cat, count: 1, me: false }]);
    expect(state.get('favourites_count')).toBe(2);
  });

  it('rolls back a failed change while keeping an earlier confirmed personal vote', () => {
    const rows = state => selectReactionRows(fromJS({ statuses: { '1': state } }), '1');
    let state = reduceReactionStatus(initial(), { type: 'WXW_REACTION_PERSONAL_CHANGED', own: '🎉' });
    const confirmed = [{ name: '❤️', count: 1, me: false }, { name: '🎉', count: 1, me: true }];
    expect(rows(state)).toEqual(confirmed);
    state = reduceReactionStatus(state, { type: 'WXW_REACTION_PENDING', choice: null });
    expect(hasReactionRow(rows(state))).toBe(false);
    state = reduceReactionStatus(state, { type: 'WXW_REACTION_PENDING' });
    expect(rows(state)).toEqual(confirmed);
    state = reduceReactionStatus(state, { type: 'WXW_REACTION_PERSONAL_CHANGED', own: null });
    expect(rows(state)).toEqual([{ name: '❤️', count: 1, me: false }]);
  });

  it('keeps an absolute count received during a write when the personal confirmation follows', () => {
    const rows = state => selectReactionRows(fromJS({ statuses: { '1': state } }), '1');
    let state = reduceReactionStatus(initial(), { type: 'WXW_REACTION_PENDING', choice: { name: '🎉' } });
    state = update(state, [{ name: '🎉', count: 6 }], '15');
    expect(rows(state)).toEqual([{ name: '❤️', count: 1, me: false }, { name: '🎉', count: 6, me: true }]);
    state = reduceReactionStatus(state, { type: 'WXW_REACTION_PERSONAL_CHANGED', own: '🎉' });
    expect(rows(state)).toEqual([{ name: '❤️', count: 1, me: false }, { name: '🎉', count: 6, me: true }]);
  });

  it('reads the native total from Status and preserves selection across shared imports', () => {
    const changed = update(initial(), [{ name: '❤️', count: 7 }, { name: 'cat', count: 2, url: '/cat.gif', static_url: '/cat.png' }]);
    expect(changed.get('favourites_count')).toBe(20);
    expect(changed.get('wxw_reactions').toJS()).toEqual([
      { name: '❤️', count: 7, me: true },
      { name: 'cat', count: 2, url: '/cat.gif', static_url: '/cat.png' },
    ]);
    expect(changed.get('wxw_own_reaction')).toBe('❤️');
    const fresh = importReactionStatus(changed, fromJS({ id: '1', favourites_count: 31, wxw_reactions: snapshot(3).reactions }));
    expect(fresh.get('favourites_count')).toBe(31);
    expect(fresh.get('favourited')).toBe(true);
    const personal = reduceReactionStatus(fresh, { type: 'WXW_REACTION_PERSONAL_CHANGED', own: null });
    expect(personal.get('favourited')).toBe(false);
    expect(personal.get('favourites_count')).toBe(31);
    expect(update(personal, [{ name: '❤️', count: 0 }]).get('favourites_count')).toBe(31);
  });

  it('clears selection on an authenticated empty snapshot and leaves native fields when the extension is unavailable', () => {
    const state = reduceReactionStatus(initial(), { type: 'WXW_REACTION_SNAPSHOT', personal: true, snapshot: snapshot(1) });
    expect(state.get('wxw_own_reaction')).toBeNull();
    const missing = reduceReactionStatus(initial(), { type: 'WXW_REACTION_UNAVAILABLE' });
    expect(missing.get('favourites_count')).toBe(20);
    expect(missing.get('favourited')).toBe(true);
    expect(missing.has('wxw_reactions')).toBe(false);
  });

  it('matches a remote shortcode to its HTTP row and keeps keycaps and skin tones as Unicode', () => {
    const name = 'cat@social.example';
    const existing = { name, count: 3, url: '/cat.gif', static_url: '/cat.png' };
    const start = importReactionStatus(undefined, fromJS({ id: '1', favourites_count: 3, wxw_reactions: [existing] }));
    const changed = update(start, [
      { name: 'cat@social.example', count: 1 }, { name: '+1', count: 1 },
      { name: '1️⃣', count: 1 }, { name: '👍🏽', count: 1 },
    ]);
    expect(changed.get('wxw_reactions').toJS()).toEqual(expect.arrayContaining([
      { ...existing, count: 1 }, { name: '+1', count: 1 },
      { name: '1️⃣', count: 1 }, { name: '👍🏽', count: 1 },
    ]));
    expect(changed.get('favourites_count')).toBe(3);
  });

  it('overwrites missed or duplicate updates and keeps pre-module likes out of the rows', () => {
    const changes = [{ name: '❤️', count: 7 }];
    const once = update(initial(), changes);
    expect(update(once, changes)).toEqual(once);
    const legacy = reduceReactionStatus(once, { type: 'WXW_REACTION_SNAPSHOT', personal: true, snapshot: { reactions: [], legacy_favourite: true } });
    expect(legacy.get('favourited')).toBe(true);
    expect(legacy.get('wxw_reactions').size).toBe(0);
    expect(legacy.get('wxw_own_reaction')).toBeNull();
    const withdrawn = importReactionStatus(legacy, fromJS({ id: '1', favourited: false }));
    expect(withdrawn.get('favourited')).toBe(false);
    expect(withdrawn.has('wxw_legacy_favourite')).toBe(false);
  });

  it('distinguishes a plain favourite from selecting a heart or withdrawing, in either stream order', () => {
    const full = (seq, plain, count = 0) => fromJS({
      id: '1', favourites_count: 7, favourited: plain, wxw_legacy_favourite: plain,
      wxw_reaction_seq: seq, wxw_reactions: count ? [{ name: '❤️', count }] : [],
    });
    const personal = (status, own, seq, reactions, plain = false) => reduceReactionStatus(status, {
      type: 'WXW_REACTION_PERSONAL_CHANGED', own, seq, reactions, legacy_favourite: plain || undefined,
    });
    const rows = status => selectReactionRows(fromJS({ statuses: { '1': status } }), '1');
    for (const publicFirst of [true, false]) {
      const start = importReactionStatus(undefined, full('10', false));
      const plain = personal(start, null, '12', [], true);
      expect(plain.get('favourited')).toBe(true);
      expect(plain.get('wxw_own_reaction')).toBeNull();
      expect(rows(importReactionStatus(plain, full('11', false)))).toEqual([]);
      expect(importReactionStatus(plain, full('11', false)).get('favourited')).toBe(true);
      const count = [{ name: '❤️', count: 2 }];
      const select = state => personal(state, '❤️', '14', count);
      const heart = publicFirst ? select(update(plain, count, '15')) : update(select(plain), count, '15');
      expect(rows(heart)).toEqual([{ name: '❤️', count: 2, me: true }]);
      expect(hasReactionRow(rows(heart))).toBe(false);
      const withdrawn = personal(heart, null, '16', [{ name: '❤️', count: 1 }]);
      expect(withdrawn.get('favourited')).toBe(false);
      expect(rows(withdrawn)).toEqual([{ name: '❤️', count: 1, me: false }]);
      expect(withdrawn.get('favourites_count')).toBe(7);
    }
  });
});

const own = (state, name, revision) => reduceReactionStatus(state, { type: 'WXW_REACTION_PERSONAL_CHANGED', own: name, revision });
const id = '123456';
const asStatus = ({ reactions, seq }) => ({ id, content: 'updated', favourited: reactions.some(row => row.me), wxw_reactions: reactions, wxw_reaction_seq: seq });
const selected = state => selectReactionRows(fromJS({ statuses: { [id]: state } }), id);

it('reconciles the private write and public counts in either order, for a first vote, switch and removal', () => {
  const receipt = (state, own, seq, reactions) => reduceReactionStatus(state, {
    type: 'WXW_REACTION_PERSONAL_CHANGED', own, seq, reactions, revision: confirmReaction(id, own, { seq, reactions }),
  });
  const row = (name, count) => ({ name, count });
  const initial = importReactionStatus(undefined, fromJS(asStatus({ reactions: [], seq: '10' })));
  let state = reduceReactionStatus(initial, { type: 'WXW_REACTION_PENDING', choice: { name: 'cat' } });
  state = update(state, [row('cat', 0)], '11');
  expect(selected(state)).toEqual([{ name: 'cat', count: 1, me: true }]);
  state = own(state, 'cat', 1);
  expect(selected(state)).toEqual([{ name: 'cat', count: 1, me: true }]);
  state = receipt(state, 'cat', '12', [row('cat', 1)]);
  expect(selected(update(state, [row('cat', 0)], '11'))).toEqual(selected(state));

  for (const publicFirst of [true, false]) {
    const fromAnotherTab = (start, own, seq, reactions) => {
      const newer = String(Number(seq) + 1);
      const apply = status => receipt(status, own, seq, reactions);
      return publicFirst ? apply(update(start, reactions, newer)) : update(apply(start), reactions, newer);
    };
    let tab = fromAnotherTab(initial, 'cat', '20', [row('cat', 2)]);
    expect(selected(tab)).toEqual([{ name: 'cat', count: 2, me: true }]);
    tab = fromAnotherTab(tab, 'owl', '22', [row('cat', 1), row('owl', 1)]);
    expect(selected(tab)).toEqual([{ name: 'cat', count: 1, me: false }, { name: 'owl', count: 1, me: true }]);
    tab = fromAnotherTab(tab, null, '24', [row('owl', 0)]);
    tab = receipt(tab, 'owl', '22', [row('owl', 1)]);
    expect(tab.get('favourited')).toBe(false);
    expect(selected(tab)).toEqual([{ name: 'cat', count: 1, me: false }]);
  }
  // A later absolute count can already include votes from other people too.
  state = receipt(update(state, [row('cat', 7)], '31'), 'cat', '30', [row('cat', 5)]);
  expect(selected(state)).toEqual([{ name: 'cat', count: 7, me: true }]);
  state = reduceReactionStatus(state, { type: 'WXW_REACTION_PENDING', choice: null });
  state = receipt(state, 'cat', '30', [row('cat', 5)]);
  expect(selected(state)).toEqual([{ name: 'cat', count: 6, me: false }]);
  expect(selected(receipt(fromJS({}), 'owl', '32', [row('owl', 2)]))).toEqual([{ name: 'owl', count: 2, me: true }]);
});

it.each(['status', 'boost', 'batch', 'single'])('keeps the viewer’s vote across a late %s HTTP response and accepts a fresh read', async shape => {
  const before = { reactions: [{ name: 'cat', count: 2, me: true }, { name: 'owl', count: 3 }], seq: '100' };
  const baseline = importReactionStatus(undefined, fromJS(asStatus(before)));
  const older = { reactions: [{ name: 'cat', count: 2, me: true }, { name: 'owl', count: 5 }], seq: '101' };
  const snapshot = async (data, during) => {
    const body = shape === 'status' ? [asStatus(data)] : shape === 'boost' ? [{ id: 'boost', reblog: asStatus(data) }] : shape === 'batch' ? { [id]: data } : data;
    const response = await api().get('/test', { adapter: async config => {
      during?.();
      return { config, headers: {}, status: 200, statusText: 'OK', data: JSON.stringify(body) };
    } });
    const result = shape === 'status' ? response.data[0] : shape === 'boost' ? response.data[0].reblog : shape === 'batch' ? response.data[id] : response.data;
    const read = reactionRead(result.wxw_reactions ?? result.reactions, id);
    return state => shape === 'status' || shape === 'boost'
      ? importReactionStatus(state, fromJS(result), read)
      : reduceReactionStatus(state, { type: 'WXW_REACTION_SNAPSHOT', snapshot: result, personal: true, read });
  };
  let state = baseline;
  const switchTo = name => { state = own(state, name, confirmReaction(id, name)); };
  const late = await snapshot(older, () => { switchTo('🎉'); switchTo('🎉'); });
  state = late(state);
  expect(selected(state)).toEqual([{ name: 'cat', count: 1, me: false }, { name: 'owl', count: 5, me: false }, { name: '🎉', count: 1, me: true }]);
  state = update(state, [{ name: '🎉', count: 7 }], '104');
  expect(selected(state).find(row => row.name === '🎉')).toEqual({ name: '🎉', count: 7, me: true });
  const echo = await snapshot({ ...older, seq: '105' }, () => switchTo('🎉'));
  state = echo(state);
  expect(selected(state).find(row => row.name === '🎉')).toEqual({ name: '🎉', count: 7, me: true });
  const lost = await snapshot({ reactions: [{ name: 'cat', count: 4, me: true }], seq: '106' });
  state = lost(state);
  expect(selected(state)).toEqual([{ name: 'cat', count: 4, me: true }]);
  const withdraw = await snapshot({ reactions: [{ name: 'cat', count: 4, me: true }], seq: '107' }, () => switchTo(null));
  state = withdraw(state);
  expect(selected(state)).toEqual([{ name: 'cat', count: 3, me: false }]);
  expect(state.get('favourited')).toBe(false);
  const firstLoad = await snapshot({ reactions: [], seq: '110' }, () => confirmReaction(id, '🎉'));
  const empty = shape === 'status' || shape === 'boost' ? undefined : fromJS({});
  state = firstLoad(empty);
  expect(selected(state)).toEqual([{ name: '🎉', count: 1, me: true }]);
  expect(state.get('favourited')).toBe(true);
});
