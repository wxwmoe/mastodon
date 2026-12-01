import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate as turn, setTimeout as wait } from 'node:timers/promises';

import { createReactionStreams } from './wxw_reaction_stream.js';

const rows = [{ name: '👍', count: 5 }, { name: 'cat@social.example', count: 0 }];

function setup(checkReaders = assert.fail, onError = assert.fail) {
  let receive, joins = 0, leaves = 0;
  const open = createReactionStreams((channel, listener, ready) => {
    assert.equal(channel, 'timeline:wxw:reactions');
    joins++; receive = listener; ready();
  }, () => { leaves++; }, checkReaders, { error: onError });
  const publish = (...posts) => receive(posts.map(([id, restricted, reactions = rows, seq = '11']) => {
    const payload = { reactions, seq };
    return restricted ? [id, payload, 1] : [id, payload];
  }));
  return { open, publish, raw: frame => receive(frame), joins: () => joins, leaves: () => leaves };
}

test('public and unlisted updates need no reader lookup and keep exact snowflakes', async () => {
  const s = setup(), id = '117672977181141585', frames = [];
  const a = s.open('1', (...frame) => frames.push(frame));
  await a.start([id, id, Number(id), { id }]);
  a.stop([Number(id), { id }]);
  s.publish([id, false], ['999', true], ['invalid', true]);
  const payload = { reactions: rows, seq: '11' };
  s.raw([[id, { reactions: rows }], [id, { reactions: rows, seq: 12 }], [id, { reactions: rows, seq: 'bad' }]]);
  s.raw([null, [id, payload, 0], [id, payload, null], [id, payload, 2], [id, payload, true], [id, payload, 1, 0]]);
  s.raw({ event: 'update', payload: [{ status_id: id, restricted: false, reactions: rows }] });
  assert.deepEqual(frames, [[id, 'update', JSON.stringify({ reactions: rows, seq: '11' })]]);
  assert.equal(s.joins(), 1);
  a.stop([id]);
  assert.equal(s.leaves(), 1);
});

test('checks only subscribed accounts for a restricted post on each update, once across tabs', async () => {
  const members = new Set(), reads = [], frames = [[], [], [], []];
  const s = setup(async (id, ids) => {
    reads.push([id, ids]); return ['scores', ids.map(account => Number(members.has(account)))];
  });
  const viewers = ['1', '1', '2', '3'].map((account, i) => s.open(account, (id, event, payload) => {
    assert.equal(event, 'update'); assert.deepEqual(JSON.parse(payload), { reactions: rows, seq: '11' });
    frames[i].push(id);
  }));
  await Promise.all(viewers.map((v, i) => v.start(i === 3 ? ['11'] : ['10'])));
  const publish = async () => { s.publish(['10', true], ['99', true]); await turn(); };
  await publish();
  assert.ok(frames.every(list => !list.length));
  members.add('1'); await publish();
  members.clear(); await publish();
  members.add('2'); await publish();
  assert.deepEqual(frames, [['10'], ['10'], ['10'], []]);
  assert.deepEqual(reads, Array.from({ length: 4 }, () => ['10', ['1', '2']]));
  viewers.forEach(v => v.close()); assert.equal(s.leaves(), 1);
});

test('omitting statuses clears just this connection while an empty or invalid array changes nothing', () => {
  const s = setup(), seen = [], other = [];
  const a = s.open('1', id => seen.push(id)), b = s.open('2', id => other.push(id));
  a.start(['10', '20']); b.start(['10']);
  a.stop([]); a.stop(null); a.stop('10');
  s.publish(['10', false], ['20', false]);
  a.stop();
  s.publish(['10', false], ['20', false]);
  a.start(['30']); s.publish(['30', false]);
  assert.deepEqual(seen, ['10', '20', '30']);
  assert.deepEqual(other, ['10', '10']);
  a.close(); b.close(); assert.equal(s.leaves(), 1);
});

test('a detached account receives no in-flight reply and a failed lookup leaves public updates working', async () => {
  let resolve, fail = false;
  const errors = [], got = [];
  const s = setup(() => fail ? Promise.reject(new Error('Redis unavailable')) : new Promise(r => { resolve = r; }), error => errors.push(error));
  const a = s.open('1', id => got.push(id));
  await a.start(['1', '2']); s.publish(['1', true]); a.stop(['1']); resolve(['scores', [1]]);
  await turn();
  await a.start(['1']); fail = true;
  s.publish(['1', true], ['2', false]); await turn();
  assert.deepEqual(got, ['2']); assert.equal(errors.length, 1);
  a.close();
});

test('bounded checks, backpressure and the 1536-post limit survive large fan-out', async () => {
  const batches = [];
  const s = setup(async (_id, ids) => { batches.push(ids.length); return ['scores', ids.map(() => 1)]; });
  let deliveries = 0, writable = true;
  const viewers = Array.from({ length: 5000 }, (_, i) => s.open(String(i + 1), () => { deliveries++; }, () => writable));
  await Promise.all(viewers.map(v => v.start(['1'])));
  s.publish(['1', true]);
  for (let i = 0; i < 25 && deliveries < 5000; i++) await turn();
  assert.equal(deliveries, 5000); assert.deepEqual(batches, [2048, 2048, 904]);
  writable = false; s.publish(['1', false]);
  for (let i = 0; i < 12; i++) await turn();
  assert.equal(deliveries, 5000);
  viewers.forEach(v => v.close());
  const ids = Array.from({ length: 1536 }, (_, i) => String(i + 1)), seen = [];
  const watcher = s.open('1', id => seen.push(id));
  await watcher.start(ids); await watcher.start(['1537']);
  s.publish(['1', false], ['2', false], ['1537', false]);
  assert.deepEqual(seen, ['2', '1537']); watcher.close();
});

test('a complete reader range covers all local batches and each new update checks again', async () => {
  const batches = [], frames = [];
  let readers = [];
  const s = setup((_id, ids, first) => {
    batches.push([ids.length, first]);
    return readers === null ? ['scores', ids.map(id => Number(id === '4999'))] : ['range', readers];
  });
  const viewers = Array.from({ length: 5000 }, (_, i) => {
    const account = String(i);
    const v = s.open(account, () => frames.push(account)); v.start(['42']); return v;
  });
  s.publish(['42', true]); await turn();
  assert.deepEqual(batches, [[2048, true]]);
  assert.deepEqual(frames, []);
  readers = ['4999', '6000'];
  s.publish(['42', true]);
  for (let i = 0; i < 25 && !frames.length; i++) await turn();
  assert.deepEqual(frames, ['4999']);
  assert.deepEqual(batches.slice(1), [[2048, true]]);
  readers = null;
  s.publish(['42', true]);
  for (let i = 0; i < 25 && frames.length < 2; i++) await turn();
  assert.deepEqual(batches.slice(2), [[2048, true], [2048, false], [904, false]]);
  assert.deepEqual(frames, ['4999', '4999']);
  viewers.forEach(viewer => viewer.close());
});

test('retries a failed shared subscription once for everyone and ignores callbacks from an old attempt', async () => {
  let attempts = 0, release, receive;
  const listeners = new Set(), frames = [];
  const open = createReactionStreams((_channel, listener, ready) => {
    assert.equal(listeners.size, 0);
    listeners.add(listener);
    receive = listener;
    if (++attempts === 1) release = ready;
    else ready();
  }, (_channel, listener) => assert.ok(listeners.delete(listener)), assert.fail, { error() {} });
  const first = open('1', id => frames.push(id)), second = open('2', id => frames.push(id));
  first.start(['11']); second.start(['11']);
  release(new Error('temporary failure'));
  await turn();
  assert.equal(listeners.size, 0);
  await wait(1100);
  assert.equal(attempts, 2);
  release(new Error('obsolete callback'));
  await turn();
  receive([['11', { reactions: rows, seq: '11' }]]);
  assert.deepEqual(frames, ['11', '11']);
  first.close(); second.close();
  assert.equal(listeners.size, 0);
});

test('coalesces only matching snapshots and emits one ordered payload per post and read', async () => {
  let release;
  const frames = [];
  const s = setup(() => new Promise(resolve => { release = resolve; }));
  const v = s.open('1', (_id, _event, payload) => frames.push(payload));
  v.start(['1', '2']);
  s.publish(['2', true]);
  s.publish(['1', false, [{ count: 1, name: 'cat@peer.test' }], '20']);
  s.publish(['1', false, [
    { reactable: true, bytes: 321, static_url: '/s', count: 4, url: '/a', name: 'cat@peer.test' },
    { count: 2, name: '🎉' },
    { name: 'quiet', count: 1, reactable: false },
    { name: 'fox@peer.test', url: '/b', bytes: 456, count: 1 },
    { name: 'fox@other.test', url: '/c', count: 1 },
    { name: 'fox@empty.test', url: '/d', bytes: 0, count: 1 },
    { name: 'blocked@other.test', bytes: 123, count: 1 },
  ], '20']);
  s.publish(['1', false, [{ count: 0, name: 'cat@peer.test', bytes: 321, reactable: true }], '21']);
  release(['scores', [0]]);
  await turn();
  assert.deepEqual(frames, [
    '{"reactions":[{"name":"cat@peer.test","count":4,"url":"/a","static_url":"/s","bytes":321,"reactable":true},{"name":"🎉","count":2},{"name":"quiet","count":1,"reactable":false},{"name":"fox@peer.test","count":1,"url":"/b","bytes":456},{"name":"fox@other.test","count":1,"url":"/c"},{"name":"fox@empty.test","count":1,"url":"/d"},{"name":"blocked@other.test","count":1}],"seq":"20"}',
    '{"reactions":[{"name":"cat@peer.test","count":0}],"seq":"21"}',
  ]);
  v.close();
});
