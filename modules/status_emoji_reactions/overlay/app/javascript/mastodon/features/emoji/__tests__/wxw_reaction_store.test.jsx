import { act, cleanup, render } from '@testing-library/react';
import { fromJS } from 'immutable';
import { afterEach, expect, it, vi } from 'vitest';

import { connectStream } from '@/mastodon/stream';

import { importReactionStatus, reduceReactionStatus, selectReactionRows } from '../wxw_reaction_state';
import { fetchReactionAccounts, receiveOwnReaction, releaseReactionTimeline, updateReaction, useStatusReactions } from '../wxw_reaction_store';
import { receiveTimelineStatuses } from '../wxw_reaction_subscriptions';
import { ReactionStatusList, ReactionTimeline } from '../wxw_reaction_timeline';

const test = vi.hoisted(() => ({ get: vi.fn(), post: vi.fn(), put: vi.fn(), delete: vi.fn(), sockets: [], bar: 'auto' }));
let state;
const dispatched = vi.fn(action => action);
const dispatch = action => typeof action === 'function' ? action(dispatch, () => state) : dispatched(action);
vi.mock('react-redux', () => ({ useSelector: select => select(state), useDispatch: () => dispatch }));
vi.mock('@/mastodon/api', async importOriginal => {
  const { default: api } = await importOriginal();
  return { default: () => ({
    put: test.put,
    post: test.post,
    delete: test.delete,
    get: (url, ...args) => api().get(url, { adapter: async config => {
      const { data } = await test.get(url, ...args);
      return { config, headers: {}, status: 200, statusText: 'OK', data: JSON.stringify(data) };
    } }),
  }) };
});
vi.mock('@/mastodon/initial_state', () => ({ getAccessToken: () => 'test', get reactionBarVisibility() { return test.bar; } }));
vi.mock('@gamestdio/websocket', () => ({
  default: class {
    static OPEN = 1;
    readyState = 0;
    send = vi.fn();
    constructor() { test.sockets.push(this); }
  },
}));

function Row({ id, detailed = false }) {
  const [rows, ref] = useStatusReactions(id, detailed);
  return <div data-id={id}><span hidden ref={ref} />{rows.map(row => row.name).join(' ')}</div>;
}

function Columns({ page }) {
  return <>
    <ReactionTimeline timeline={page}>
      {page === 'home' ? <><Row key='1' id='1' /><Row key='2' id='2' /><Row key='3' id='3' /></> : <Row key='4' id='4' />}
    </ReactionTimeline>
    <ReactionTimeline timeline='pinned'><Row id='1' detailed /></ReactionTimeline>
  </>;
}

afterEach(() => {
  cleanup();
  test.bar = 'auto';
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

it('skips page and live reaction subscriptions and REST polling when the bar is hidden', async () => {
  test.bar = 'never';
  vi.useFakeTimers();
  state = fromJS({ statuses: { '1': {}, '2': {}, '3': {} }, meta: { streaming_api_base_url: 'ws://stream.test' } });
  const sockets = test.sockets.length;
  const view = render(<ReactionStatusList timeline='home' statusIds={fromJS(['1'])}>timeline</ReactionStatusList>);
  act(() => {
    receiveTimelineStatuses('home', [{ id: '2' }]);
    receiveTimelineStatuses('home', [{ id: '3' }], true);
    window.dispatchEvent(new Event('focus'));
  });
  await act(() => vi.advanceTimersByTimeAsync(30100));
  expect(view.container.textContent).toBe('timeline');
  expect(test.sockets).toHaveLength(sockets);
  expect(test.get).not.toHaveBeenCalled();
  expect(test.post).not.toHaveBeenCalled();
});

it('retains posts within a timeline, releases just its posts on navigation, and polls only visible posts while disconnected', async () => {
  vi.useFakeTimers();
  const observers = new Map();
  vi.stubGlobal('IntersectionObserver', class {
    constructor(callback) { this.callback = callback; }
    observe(node) { this.id = node.dataset.id; observers.set(this.id, this.callback); }
    disconnect() { observers.delete(this.id); }
  });
  const record = { wxw_own_reaction: null, wxw_reactions: [{ name: '❤️', count: 1 }] };
  state = fromJS({ statuses: { '1': record, '2': record, '3': record, '4': record }, meta: { streaming_api_base_url: 'ws://stream.test' } });
  test.get.mockResolvedValue({ data: { reactions: [], seq: '10' } });
  test.post.mockResolvedValue({ data: {} });
  const userReceived = vi.fn();
  const stopUser = dispatch(connectStream('user', {}, () => ({ onConnect() {}, onDisconnect() {}, onReceive: userReceived })));
  const view = render(<Columns page='home' />);
  const [socket] = test.sockets;
  const frames = () => socket.send.mock.calls.map(([data]) => JSON.parse(data));
  const received = (stream, event, payload = {}) => socket.onmessage({ data: JSON.stringify({
    stream, event, payload: JSON.stringify(payload),
  }) });
  const advance = ms => act(() => vi.advanceTimersByTimeAsync(ms));

  act(() => { socket.readyState = 1; socket.onopen(); observers.forEach(cb => cb([{ isIntersecting: true }])); });
  await advance(100);
  expect(test.sockets).toHaveLength(1);
  expect(frames()[0]).toEqual({ type: 'subscribe', stream: 'user' });
  expect(frames()[1].type).toBe('subscribe');
  expect(frames()[1].statuses.sort()).toEqual(['1', '2', '3']);
  expect(view.container.textContent).toContain('❤️');
  act(() => { observers.forEach(cb => cb([{ isIntersecting: false }])); window.dispatchEvent(new Event('focus')); });
  await advance(60050);
  expect(frames()).toHaveLength(2);
  expect(test.get).not.toHaveBeenCalled();
  expect(test.post).not.toHaveBeenCalled();
  const reactions = [{ name: 'cat', count: 2, url: '/cat.gif', static_url: '/cat.png' }];
  act(() => received(['wxw:reactions', '1'], 'update', { reactions, seq: '42' }));
  expect(dispatched).toHaveBeenCalledWith({ type: 'WXW_REACTION_UPDATE', id: '1', reactions, seq: '42' });
  expect(userReceived).not.toHaveBeenCalled();
  const calls = dispatched.mock.calls.length;
  act(() => received(['user'], 'update', { id: '1', content: 'hello' }));
  expect(userReceived).toHaveBeenCalledTimes(1);
  expect(dispatched.mock.calls).toHaveLength(calls);
  await advance(100);
  expect(test.get).not.toHaveBeenCalled();

  view.rerender(<Columns page='bookmarks' />);
  act(() => observers.get('4')([{ isIntersecting: true }]));
  await advance(100);
  expect(frames().slice(-2)).toEqual([
    { type: 'unsubscribe', stream: 'wxw:reactions', statuses: ['2', '3'] },
    { type: 'subscribe', stream: 'wxw:reactions', statuses: ['4'] },
  ]);
  act(() => observers.get('4')([{ isIntersecting: false }]));
  await advance(100);
  act(() => { socket.readyState = 3; socket.onclose(); });
  await advance(30100);
  expect(test.get).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/1/reactions');
  act(() => { socket.readyState = 1; socket.onopen(); });
  await advance(60050);
  expect(test.get).toHaveBeenCalledTimes(1);
  expect(frames().at(-1)).toEqual({ type: 'subscribe', stream: 'wxw:reactions', statuses: ['1', '4'] });
  act(() => received(['wxw:reactions', '1'], 'update', { reactions, seq: '42' }));
  await advance(100);
  expect(test.get).toHaveBeenCalledTimes(1);
  act(() => { received(['wxw:reactions', '1'], 'unavailable'); socket.readyState = 3; socket.onclose(); });
  await advance(30100);
  expect(test.get).toHaveBeenCalledTimes(1);
  expect(test.post).not.toHaveBeenCalled();
  view.unmount();
  await advance(150);
  stopUser();
});

it('subscribes whole pages immediately, batches live originals for 100ms, and keeps hidden windows subscribed', async () => {
  vi.useFakeTimers();
  const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false);
  const record = { wxw_own_reaction: null, wxw_reactions: [] };
  state = fromJS({ statuses: { '10': record, '11': record, '12': record, '90': { ...record, reblog: '10' }, '20': record },
    timelines: { home: { pendingItems: ['12'] }, list: {} }, meta: { streaming_api_base_url: 'ws://stream.test' } });
  const page = (timeline, ids) => <ReactionStatusList timeline={timeline} statusIds={fromJS(ids)}>{null}</ReactionStatusList>;
  test.sockets.at(-1)?.send.mockClear();
  const view = render(page('home', ['10', '11', '90', null]));
  const socket = test.sockets.at(-1);
  const frames = () => socket.send.mock.calls.map(([frame]) => JSON.parse(frame));
  const join = statuses => ({ type: 'subscribe', stream: 'wxw:reactions', statuses });
  const clear = { type: 'unsubscribe', stream: 'wxw:reactions' };
  const tick = ms => act(() => vi.advanceTimersByTimeAsync(ms));
  try {
    if (socket.readyState !== 1) act(() => { socket.readyState = 1; socket.onopen(); });
    await tick(0);
    expect(frames()).toEqual([join(['10', '11', '12'])]);
    act(() => receiveTimelineStatuses('home', [{ id: '90', reblog: { id: '10' } }, { id: '13' }]));
    await tick(0);
    expect(frames().at(-1)).toEqual(join(['13']));
    hidden.mockReturnValue(true);
    act(() => { document.dispatchEvent(new Event('visibilitychange')); window.dispatchEvent(new Event('resize')); });
    act(() => receiveTimelineStatuses('home', [{ id: '14' }], true));
    await tick(60);
    act(() => receiveTimelineStatuses('home', [{ id: '99', reblog: { id: '15' } }], true));
    await tick(39);
    expect(frames()).toHaveLength(2);
    await tick(1);
    expect(frames().at(-1)).toEqual(join(['14', '15']));
    const reactions = [{ name: 'cat', count: 1 }];
    act(() => socket.onmessage({ data: JSON.stringify({ stream: ['wxw:reactions', '15'], event: 'update', payload: JSON.stringify({ reactions, seq: '5' }) }) }));
    expect(dispatched).toHaveBeenCalledWith({ type: 'WXW_REACTION_UPDATE', id: '15', reactions, seq: '5' });
    hidden.mockReturnValue(false);
    act(() => { document.dispatchEvent(new Event('visibilitychange')); window.dispatchEvent(new Event('resize')); });
    await tick(120);
    expect(frames()).toHaveLength(3);
    view.rerender(page('list', ['20']));
    await tick(0);
    expect(frames().slice(3)).toEqual([clear, join(['20'])]);
    act(() => receiveTimelineStatuses('home', [{ id: '16' }]));
    view.unmount();
    await tick(150);
    expect(frames().slice(5)).toEqual([clear]);
  } finally {
    hidden.mockRestore();
  }
});

const idsFrom = (first, length) => Array.from({ length }, (_, i) => String(first + i));
const tick = ms => act(() => vi.advanceTimersByTimeAsync(ms));

async function openColumns(layout, columns, { reblogs = {}, missing = [] } = {}) {
  vi.useFakeTimers();
  const observers = new Map();
  vi.stubGlobal('IntersectionObserver', class {
    constructor(callback) { this.callback = callback; }
    observe(node) { this.id = node.dataset.id; observers.set(this.id, this.callback); }
    disconnect() { observers.delete(this.id); }
  });
  const record = { wxw_own_reaction: null, wxw_reactions: [] };
  state = fromJS({
    meta: { layout, streaming_api_base_url: 'ws://stream.test' },
    timelines: Object.fromEntries(columns.map(([name]) => [name, {}])),
    statuses: Object.fromEntries(columns.flatMap(([, ids, mounted, featured = []]) =>
      [...featured, ...ids, ...mounted].filter(id => !missing.includes(id)).map(id => [id, reblogs[id] ? { ...record, reblog: reblogs[id] } : record]),
    )),
  });
  test.get.mockReset().mockResolvedValue({ data: { reactions: [], seq: '10' } });
  test.post.mockReset().mockResolvedValue({ data: {} });
  test.sockets.at(-1)?.send.mockClear();
  const view = render(<>{columns.map(([name, ids, mounted, featured = []]) =>
    <ReactionStatusList key={name} timeline={name} statusIds={fromJS(ids)} featuredStatusIds={fromJS(featured)}>
      <div className='scrollable'>{mounted.map(id =>
        <article key={id} aria-posinset={[...featured, ...ids].indexOf(id) + 1}><Row id={reblogs[id] ?? id} /></article>,
      )}</div>
    </ReactionStatusList>,
  )}</>);
  const socket = test.sockets.at(-1);
  if (socket.readyState !== 1) act(() => { socket.readyState = 1; socket.onopen(); });
  await tick(0);
  return {
    socket,
    frames: () => socket.send.mock.calls.map(([frame]) => JSON.parse(frame)),
    see: (ids, visible = true) => act(() => ids.forEach(id => observers.get(id)([{ isIntersecting: visible }]))),
    page: async (name, ids) => {
      act(() => receiveTimelineStatuses(name, ids.map(id => typeof id === 'string' ? { id } : id)));
      await tick(0);
    },
    close: async () => { view.unmount(); await tick(150); },
  };
}

it('batches visible posts across columns for 100ms and drops posts that leave before sending', async () => {
  const columns = [
    ['home', ['1', '2'], ['1', '2']],
    ['list', ['3', '4'], ['3', '4']],
  ];
  const col = await openColumns('multi-column', columns, { missing: ['1', '2', '3', '4'] });
  try {
    col.see(['1', '2']);
    await tick(60);
    col.see(['1'], false);
    col.see(['3']);
    await tick(39);
    expect(test.get).not.toHaveBeenCalled();
    expect(test.post).not.toHaveBeenCalled();
    await tick(1);
    expect(test.post).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/reactions', ['2', '3']);

    col.see(['4']);
    await tick(99);
    col.see(['4'], false);
    await tick(1);
    expect(test.post).toHaveBeenCalledTimes(1);
    expect(test.get).not.toHaveBeenCalled();
  } finally { await col.close(); }
});

it('uses empty and populated public stream snapshots without requesting the signed-in viewer’s selection', async () => {
  const ids = ['1', '2'];
  const col = await openColumns('single-column', [['public', ids, ids]]);
  try {
    const row = { name: 'cat@peer.example', count: 4, url: '/cat.gif', static_url: '/cat.png', reactable: true };
    for (const [id, reactions] of [['1', []], ['2', [row]]]) {
      const payload = fromJS({ id, wxw_reactions: reactions, wxw_reaction_seq: '20' });
      state = state.setIn(['statuses', id], importReactionStatus(undefined, payload));
    }
    col.see(ids);
    act(() => window.dispatchEvent(new Event('focus')));
    await tick(30100);
    expect(selectReactionRows(state, '2')).toEqual([{ ...row, me: false }]);
    expect(col.frames()).toContainEqual({ type: 'subscribe', stream: 'wxw:reactions', statuses: ids });
    expect(test.get).not.toHaveBeenCalled();
    expect(test.post).not.toHaveBeenCalled();
  } finally { await col.close(); }
});

it('drops pending REST reads when timeline payloads supply the snapshots before the batch is sent', async () => {
  const ids = ['1', '2', '3'];
  const col = await openColumns('single-column', [['home', ids, ids]], { missing: ids });
  try {
    col.see(ids);
    await tick(50);
    for (const [id, reactions] of [['1', []], ['2', [{ name: '🎉', count: 2, me: true }]]]) {
      const payload = fromJS({ id, favourited: reactions.length > 0, wxw_reactions: reactions, wxw_reaction_seq: '20' });
      state = state.setIn(['statuses', id], importReactionStatus(undefined, payload));
    }
    await tick(50);
    expect(test.get).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/3/reactions');
    expect(test.post).not.toHaveBeenCalled();
  } finally { await col.close(); }
});

it('polls the current viewport on foreground after an offline intersection change', async () => {
  const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false);
  const col = await openColumns('single-column', [['home', ['1', '2'], ['1', '2']]]);
  try {
    col.see(['1']);
    act(() => { col.socket.readyState = 3; col.socket.onclose(); });
    hidden.mockReturnValue(true);
    col.see(['1'], false);
    col.see(['2']);
    await tick(30100);
    expect(test.get).not.toHaveBeenCalled();
    hidden.mockReturnValue(false);
    act(() => document.dispatchEvent(new Event('visibilitychange')));
    await tick(100);
    expect(test.get).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/2/reactions');
    await tick(30000);
    expect(test.get).toHaveBeenCalledTimes(2);
    expect(test.get).toHaveBeenLastCalledWith('/api/v1/wxw/statuses/2/reactions');
    expect(test.post).not.toHaveBeenCalled();
  } finally { await col.close(); hidden.mockRestore(); }
});

it('defers queued reads until foreground and skips complete live summaries', async () => {
  const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false);
  const col = await openColumns('single-column', [['home', ['1', '2'], ['1', '2']]], { missing: ['2'] });
  try {
    col.see(['2']);
    hidden.mockReturnValue(true);
    await tick(120);
    expect(test.get).not.toHaveBeenCalled();
    col.see(['2'], false);
    col.see(['1']);
    const before = col.frames().length;
    hidden.mockReturnValue(false);
    act(() => document.dispatchEvent(new Event('visibilitychange')));
    await tick(30100);
    expect(col.frames()).toHaveLength(before);
    expect(test.get).not.toHaveBeenCalled();
    expect(test.post).not.toHaveBeenCalled();
  } finally { await col.close(); hidden.mockRestore(); }
});

it.each([false, true])('restores only the final visible page on foreground (background reconnect: %s)', async reconnect => {
  const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(false);
  const col = await openColumns('single-column', [['home', idsFrom(1, 40), ['1', '21']]]);
  try {
    await col.page('home', idsFrom(41, 1536));
    const before = col.frames().length;
    hidden.mockReturnValue(true);
    col.see(['21']);
    col.see(['21'], false);
    col.see(['1']);
    if (reconnect) {
      act(() => { col.socket.readyState = 3; col.socket.onclose(); });
      act(() => { col.socket.readyState = 1; col.socket.onopen(); });
    }
    await tick(120);
    const background = col.frames().slice(before);
    expect(background.flatMap(frame => frame.statuses)).toEqual(reconnect ? idsFrom(41, 1536) : []);
    hidden.mockReturnValue(false);
    act(() => {
      document.dispatchEvent(new Event('visibilitychange'));
      window.dispatchEvent(new Event('focus'));
    });
    await tick(120);
    expect(col.frames().slice(before + background.length)).toEqual([{ type: 'subscribe', stream: 'wxw:reactions', statuses: idsFrom(1, 20) }]);
    expect(test.get).not.toHaveBeenCalled();
    expect(test.post).not.toHaveBeenCalled();
  } finally { await col.close(); hidden.mockRestore(); }
});

it('resubscribes evicted originals together when scrolling back or jumping to the top in one column', async () => {
  const top = ['1', '2', '3'];
  const column = await openColumns('single-column', [['home', idsFrom(1, 20), top]]);
  try {
    column.see(top);
    column.see(top, false);
    await column.page('home', idsFrom(21, 1536));
    const before = column.frames();
    expect(before.every(frame => frame.type === 'subscribe')).toBe(true);
    column.see(top);
    await tick(100);
    expect(column.frames().slice(before.length)).toEqual([{ type: 'subscribe', stream: 'wxw:reactions', statuses: idsFrom(1, 20) }]);
    column.see(top, false);
    column.see(top);
    await tick(100);
    expect(column.frames()).toHaveLength(before.length + 1);
    expect(test.get).not.toHaveBeenCalled();
  } finally { await column.close(); }
});

it('keeps a visible post eligible for disconnected polling after its subscription is released', async () => {
  const column = await openColumns('single-column', [['home', ['1'], ['1']]]);
  try {
    column.see(['1']);
    await column.page('home', idsFrom(2, 1536));
    act(() => releaseReactionTimeline('home'));
    act(() => { column.socket.readyState = 3; column.socket.onclose(); });
    await tick(30100);
    expect(test.get).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/1/reactions');
    expect(test.post).not.toHaveBeenCalled();
  } finally { await column.close(); }
});

it('retains the whole revisited page across a reconnect and polls only its visible post', async () => {
  const first = idsFrom(1, 20);
  const column = await openColumns('single-column', [['home', first, ['1']]]);
  try {
    await column.page('home', idsFrom(21, 1531));
    act(() => { column.socket.readyState = 3; column.socket.onclose(); });
    column.see(['1']);
    await tick(30100);
    expect(test.get).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/1/reactions');
    expect(test.post).not.toHaveBeenCalled();
    act(() => { column.socket.readyState = 1; column.socket.onopen(); });
    await tick(0);
    expect(column.frames().at(-1).statuses).toEqual(expect.arrayContaining(first));
  } finally { await column.close(); }
});

it('reclaims only old offscreen originals exclusive to the active column and restores them on return', async () => {
  const cols = await openColumns('multi-column', [['pinned', ['1', '2'], ['1']], ['home', idsFrom(2, 999), ['3', '4', '5']]]);
  try {
    cols.see(['1', '3']);
    const before = cols.frames().length;
    const page = idsFrom(1001, 20);
    await cols.page('home', [...page, { id: '2001', reblog: { id: '1001' } }]);
    expect(cols.frames().slice(before)).toEqual([
      { type: 'unsubscribe', stream: 'wxw:reactions', statuses: idsFrom(4, 20) },
      { type: 'subscribe', stream: 'wxw:reactions', statuses: page },
    ]);
    cols.see(['4', '5']);
    await tick(100);
    expect(cols.frames().slice(before + 2)).toEqual([
      { type: 'unsubscribe', stream: 'wxw:reactions', statuses: idsFrom(24, 18) },
      { type: 'subscribe', stream: 'wxw:reactions', statuses: idsFrom(4, 18) },
    ]);
  } finally { await cols.close(); }
});

it('starts checking single-column pages at 1500 distinct originals without sending retained IDs', async () => {
  const column = await openColumns('single-column', [['home', idsFrom(1, 1499), ['1']]]);
  try {
    const position = vi.spyOn(document.querySelector('article'), 'getAttribute');
    column.see(['1']);
    expect(position).not.toHaveBeenCalledWith('aria-posinset');
    column.see(['1'], false);
    await column.page('home', [{ id: '2000', reblog: { id: '1' } }]);
    column.see(['1']);
    expect(position).not.toHaveBeenCalledWith('aria-posinset');
    column.see(['1'], false);
    await column.page('home', ['1500']);
    const before = column.frames().length;
    column.see(['1']);
    expect(position).toHaveBeenCalledWith('aria-posinset');
    await tick(100);
    expect(column.frames()).toHaveLength(before);
  } finally { await column.close(); }
});

it.each(['single-column', 'multi-column'])('restores the current page and the next page in the direction of travel in %s', async layout => {
  const ids = idsFrom(1, 140);
  const column = await openColumns(layout, [['home', ids, ['29', '63', '83', '118']]]);
  try {
    const limit = layout === 'single-column' ? 1536 : 1000;
    // Normal page arrivals, small enough for the advanced layout to reclaim its own older posts.
    for (let n = 0; n < limit; n += 20) await column.page('home', idsFrom(141 + n, Math.min(20, limit - n)));
    const scroller = document.querySelector('.scrollable');
    const enter = async (id, top) => {
      const before = column.frames().length;
      scroller.scrollTop = top;
      column.see([id]);
      await tick(100);
      column.see([id], false);
      const result = column.frames().slice(before);
      if (layout === 'single-column') expect(result.every(frame => frame.type === 'subscribe')).toBe(true);
      else if (result.length) expect(result[0].type).toBe('unsubscribe');
      return result.filter(frame => frame.type === 'subscribe').map(frame => frame.statuses);
    };
    expect(await enter('29', 100)).toEqual([idsFrom(21, 20)]);
    expect(await enter('83', 900)).toEqual([idsFrom(81, 20)]);
    expect(await enter('63', 300)).toEqual([idsFrom(61, 20), idsFrom(41, 20)]);
    expect(await enter('118', 1300)).toEqual([idsFrom(101, 20), idsFrom(121, 20)]);
    expect(await enter('63', 300)).toEqual([]);
    expect(test.get).not.toHaveBeenCalled();
    expect(test.post).not.toHaveBeenCalled();
  } finally { await column.close(); }
});

it('recovers the displayed boost position across pinned posts and skips duplicate originals and gaps', async () => {
  const ids = idsFrom(1, 40);
  ids[23] = '1024';
  ids[25] = 'gap';
  ids[28] = '1029';
  const reblogs = { 1005: '5', 1024: '5', 1029: '5' };
  const column = await openColumns('single-column', [['home', ids, ['1024'], ['1005']]], { reblogs, missing: ['gap'] });
  try {
    await column.page('home', idsFrom(2000, 1536));
    const before = column.frames().length;
    column.see(['5']);
    await tick(100);
    expect(column.frames().slice(before).map(frame => frame.statuses)).toEqual([
      [...idsFrom(20, 4), '5', '25', '27', '28', ...idsFrom(30, 10)],
    ]);
    expect(test.get).not.toHaveBeenCalled();
  } finally { await column.close(); }
});

it('can cross the soft limit when a newly opened column has no old posts to release', async () => {
  const cols = await openColumns('multi-column', [['pinned', idsFrom(1, 1000), ['1']], ['home', [], []]]);
  try {
    cols.see(['1']);
    const before = cols.frames().length;
    await cols.page('home', idsFrom(1001, 20));
    expect(cols.frames().slice(before)).toEqual([{ type: 'subscribe', stream: 'wxw:reactions', statuses: idsFrom(1001, 20) }]);
  } finally { await cols.close(); }
});

it('uses arrival order within the remaining column after a shared post becomes exclusive', async () => {
  const cols = await openColumns('multi-column', [['other', ['1', '2000'], []], ['home', idsFrom(2, 998), []]]);
  try {
    await cols.page('home', ['1']);
    act(() => releaseReactionTimeline('other'));
    await tick(100);
    const before = cols.frames().length;
    await cols.page('home', ['1001', '1002']);
    expect(cols.frames().slice(before)).toEqual([
      { type: 'unsubscribe', stream: 'wxw:reactions', statuses: ['2'] },
      { type: 'subscribe', stream: 'wxw:reactions', statuses: ['1001', '1002'] },
    ]);
  } finally { await cols.close(); }
});

it('keeps a newer personal update received during a write and reads only the changed status when offline', async () => {
  test.get.mockClear();
  const id = '99';
  let store = fromJS({ statuses: { [id]: { wxw_own_reaction: null, wxw_reactions: [] } } });
  const apply = action => { store = store.updateIn(['statuses', id], row => reduceReactionStatus(row, action)); };
  let finish;
  test.put.mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }));
  const writing = updateReaction(id, { name: 'cat' }, false)(apply, () => store);
  apply({ type: 'WXW_REACTION_PERSONAL_CHANGED', own: '🎉' });
  finish({ data: {} });
  await writing;
  expect(store.getIn(['statuses', id, 'wxw_own_reaction'])).toBe('🎉');
  expect(test.get).not.toHaveBeenCalled();

  test.delete.mockResolvedValue({ data: {} });
  test.get.mockResolvedValueOnce({ data: { reactions: [{ name: '🍮', count: 1, me: true }], seq: '10' } });
  await updateReaction(id, { name: '🎉' }, true)(apply, () => store);
  expect(test.get).toHaveBeenCalledExactlyOnceWith('/api/v1/wxw/statuses/99/reactions');
  expect(store.getIn(['statuses', id, 'wxw_own_reaction'])).toBe('🍮');
});

it.each(['HTTP', 'user stream'])('keeps the same visible vote when %s confirms first', async first => {
  const id = '103';
  let store = fromJS({ meta: { streaming_api_base_url: 'ws://stream.test' }, statuses: { [id]: {
    wxw_own_reaction: null, wxw_reactions: [],
  } } });
  const apply = action => { store = store.updateIn(['statuses', id], row => reduceReactionStatus(row, action)); };
  const stop = connectStream('user', {}, () => ({ onConnect() {}, onDisconnect() {}, onReceive() {} }))(apply, () => store);
  const socket = test.sockets.at(-1);
  if (socket.readyState !== 1) { socket.readyState = 1; socket.onopen(); }
  const cat = { name: 'cat', url: '/cat.gif', static_url: '/cat.png' };
  test.get.mockClear();
  try {
    for (const remove of [false, true]) {
      let finish;
      (remove ? test.delete : test.put).mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }));
      const write = updateReaction(id, cat, remove)(apply, () => store);
      const visible = () => expect(selectReactionRows(store, id)).toEqual(remove ? [] : [{ ...cat, count: 1, me: true }]);
      const confirm = () => receiveOwnReaction(id, remove ? null : cat.name)(apply, () => store);
      visible();
      if (first === 'user stream') { confirm(); visible(); }
      finish({ data: {} });
      await write;
      visible();
      if (first === 'HTTP') { confirm(); visible(); }
    }
    expect(test.get).not.toHaveBeenCalled();
  } finally {
    stop();
  }
});

it('writes the qualified source, selects the local vote immediately and rolls it back on rejection', async () => {
  const id = '94';
  const remote = { name: 'cat@peer.test', reactable: true, count: 3, url: '/remote.gif' };
  let store = fromJS({ statuses: { [id]: { wxw_own_reaction: null, wxw_reactions: [remote] } } });
  const apply = action => { store = store.updateIn(['statuses', id], row => reduceReactionStatus(row, action)); };
  let fail;
  test.put.mockImplementationOnce(() => new Promise((_resolve, reject) => { fail = reject; }));
  const write = updateReaction(id, remote, false)(apply, () => store);
  expect(test.put).toHaveBeenLastCalledWith('/api/v1/wxw/statuses/94/reactions/cat%40peer.test');
  expect(selectReactionRows(store, id)).toMatchObject([{ name: remote.name, count: 3, me: false }, { name: 'cat', count: 1, me: true }]);
  fail(new Error('image changed'));
  await expect(write).rejects.toThrow('image changed');
  expect(selectReactionRows(store, id)).toMatchObject([{ name: remote.name, count: 3, me: false }]);
});

it('caches merged account pages separately and refreshes them when source membership changes at the same total', async () => {
  const id = '95';
  const remote = { name: 'cat@first.test', reactable: true, count: 2 };
  let store = fromJS({ statuses: { [id]: { wxw_reactions: [remote] } } });
  const load = merged => fetchReactionAccounts(id, 'cat', merged)(vi.fn(), () => store);
  test.get.mockReset().mockResolvedValue({ data: { accounts: [] } });
  const first = load(true);
  await first;
  expect(load(true)).toBe(first);
  await load(false);
  store = store.setIn(['statuses', id, 'wxw_reactions', 0, 'name'], 'cat@second.test');
  expect(load(true)).not.toBe(first);
  expect(test.get.mock.calls.map(([path]) => path.split('/').at(-1))).toEqual(['accounts?merged=true', 'accounts', 'accounts?merged=true']);
});

it('keys the merged remote roster by the active sources with the same shortcode and byte size', async () => {
  const id = '96';
  const rows = [
    { name: 'cat@first.test', bytes: 21, count: 1 },
    { name: 'cat@second.test', bytes: 21, count: 2 },
    { name: 'cat@other.test', bytes: 32, count: 3 },
  ];
  let store = fromJS({ statuses: { [id]: { wxw_reactions: rows } } });
  const load = (source = rows[0]) => fetchReactionAccounts(id, source.name, true, source.bytes)(vi.fn(), () => store);
  test.get.mockReset().mockResolvedValue({ data: { accounts: [] } });
  const first = load();
  await first;
  expect(test.get).toHaveBeenCalledWith('/api/v1/wxw/statuses/96/reactions/cat/accounts?merged=true&bytes=21', { params: { limit: 10 } });
  expect(load(rows[1])).toBe(first);
  store = store.setIn(['statuses', id, 'wxw_reactions', 2, 'count'], 4);
  expect(load()).toBe(first);
  store = store.setIn(['statuses', id, 'wxw_reactions', 1, 'name'], 'cat@third.test');
  expect(load()).not.toBe(first);
  expect(test.get).toHaveBeenCalledTimes(2);
});

it('reuses account pages for continuously subscribed reactions and expires them only when needed', async () => {
  vi.useFakeTimers();
  const id = '41';
  const record = { wxw_own_reaction: null, wxw_reactions: ['cat', 'fox'].map(name => ({ name, count: 2 })) };
  state = fromJS({ statuses: { [id]: record }, meta: { streaming_api_base_url: 'ws://stream.test' } });
  test.get.mockReset().mockResolvedValue({ data: { accounts: [] } });
  const load = name => dispatch(fetchReactionAccounts(id, name));
  const requests = () => test.get.mock.calls.filter(([url]) => url.endsWith('/accounts')).length;
  const advance = ms => act(() => vi.advanceTimersByTimeAsync(ms));
  const view = render(<Row id={id} detailed />);
  const socket = test.sockets.at(-1);
  const change = delta => socket.onmessage({ data: JSON.stringify({
    stream: ['wxw:reactions', id], event: 'update', payload: JSON.stringify({ reactions: [{ name: 'cat', count: delta }], seq: '42' }),
  }) });
  act(() => { socket.readyState = 1; socket.onopen(); });
  await advance(100);
  const first = load('cat');
  expect(load('cat')).toBe(first);
  await first;
  const fox = load('fox');
  await fox;
  await advance(16000);
  expect(load('cat')).toBe(first);
  act(() => { change(3); change(2); });
  expect(requests()).toBe(2);
  expect(load('fox')).toBe(fox);
  await load('cat');
  expect(requests()).toBe(3);

  act(() => { socket.readyState = 3; socket.onclose(); });
  const offline = load('fox');
  await offline;
  expect(offline).not.toBe(fox);
  await advance(14000);
  expect(load('fox')).toBe(offline);
  await advance(1001);
  await load('fox');
  expect(requests()).toBe(5);
  act(() => { socket.readyState = 1; socket.onopen(); });
  await advance(100);
  await load('fox');
  expect(requests()).toBe(6);

  view.rerender(<Row id='42' detailed />);
  view.rerender(<Row id={id} detailed />);
  await advance(100);
  await load('fox');
  expect(test.get.mock.calls.filter(([url]) => url.endsWith('fox/accounts'))).toHaveLength(5);
  act(() => socket.onmessage({ data: JSON.stringify({ stream: ['wxw:reactions', id], event: 'unavailable', payload: '{}' }) }));
  const count = requests();
  await expect(load('fox')).resolves.toBeNull();
  expect(requests()).toBe(count);
  view.unmount();
  await advance(150);
});

it('invalidates both personal choices and keeps an older request from replacing the newer page', async () => {
  const id = '51';
  const names = ['cat', 'fox', 'owl'];
  let store = fromJS({ statuses: { [id]: { wxw_own_reaction: 'cat', wxw_reactions: names.map(name => ({ name, count: 2 })) } } });
  const apply = action => { store = store.updateIn(['statuses', id], row => reduceReactionStatus(row, action)); };
  const load = name => fetchReactionAccounts(id, name)(apply, () => store);
  test.put.mockClear();
  await expect(updateReaction(id, { name: 'cat' }, false)(apply, () => store)).resolves.toBe(false);
  expect(test.put).not.toHaveBeenCalled();
  test.get.mockReset().mockResolvedValue({ data: { accounts: [] } });
  let release;
  test.get.mockImplementationOnce(() => new Promise(resolve => { release = resolve; }));
  const late = load('cat');
  await load('fox');
  const owl = load('owl');
  await owl;
  receiveOwnReaction(id, 'fox')(apply, () => store);
  expect(test.get).toHaveBeenCalledTimes(3);
  expect(load('owl')).toBe(owl);
  const next = load('cat');
  await next;
  await load('fox');
  release({ data: { accounts: [] } });
  await late;
  expect(load('cat')).toBe(next);
  expect(test.get).toHaveBeenCalledTimes(5);
  receiveOwnReaction(id, null)(apply, () => store);
  expect(load('cat')).toBe(next);
  await load('fox');
  expect(test.get).toHaveBeenCalledTimes(6);

  test.put.mockResolvedValue({ data: {} });
  test.get.mockResolvedValueOnce({ data: { reactions: names.map(name => ({ name, count: 2, me: name === 'cat' })), seq: '20' } });
  await updateReaction(id, { name: 'cat' }, false)(apply, () => store);
  const mine = load('cat');
  expect(mine).not.toBe(next);
  await mine;
  expect(load('owl')).toBe(owl);
  test.delete.mockResolvedValue({ data: {} });
  test.get.mockResolvedValueOnce({ data: { reactions: names.map(name => ({ name, count: 2 })), seq: '21' } });
  await updateReaction(id, { name: 'cat' }, true)(apply, () => store);
  expect(load('cat')).not.toBe(mine);
});
