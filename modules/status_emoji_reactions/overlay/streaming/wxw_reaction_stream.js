export const reactionChannel = 'wxw:reactions';
const maxWatches = 1536;
const fanoutBatchSize = 512;
const maxQueuedUpdates = 1024;
const readerBatchSize = 2048;

// Read the expiry and the clock from the same Redis server, including at the exact deadline.
const checkExpiry = `
  local limit = tonumber(ARGV[1])
  local count = limit > 0 and redis.call('ZCARD', KEYS[1])
  if count == 0 then return { 'range', {} } end
  local now = tonumber(redis.call('TIME')[1])
  if count and count <= limit then
    return { 'range', redis.call('ZRANGE', KEYS[1], '(' .. now, '+inf', 'BYSCORE') }
  end
  local scores = redis.call('ZMSCORE', KEYS[1], unpack(ARGV, 2))
  for i, expiry in ipairs(scores) do
    scores[i] = expiry and tonumber(expiry) > now and 1 or 0
  end
  return { 'scores', scores }
`;

export function checkReactionReaders(redis, key, accounts, firstBatch = true) {
  const rangeLimit = firstBatch ? Math.min(accounts.length, readerBatchSize) : 0;
  return redis.eval(checkExpiry, 1, key, rangeLimit, ...accounts);
}

function postKey(id) {
  if (typeof id !== 'string' || !/^[1-9]\d{0,18}$/.test(id)) return;
  const key = BigInt(id);
  if (key <= 9223372036854775807n) return key;
}

/**
 * @typedef {{start(statusIds: unknown): void, stop(statusIds: unknown): void, close(): void}} ReactionSubscription
 * @returns {(viewer: string, send: (id: string, event: string, payload: string) => void, writable?: () => boolean) => ReactionSubscription}
 */
export function createReactionStreams(subscribe, unsubscribe, checkReaders, log) {
  const audiences = new Map();
  const broadcasts = new Map();
  const channel = 'timeline:wxw:reactions';
  let listener;
  let retry;
  let retryDelay = 1000;
  let broadcasting = false;

  async function permittedReaders(id, members) {
    const accounts = [...new Set(Array.from(members, viewer => viewer.accountId).filter(Boolean))];
    const allowed = new Set();
    for (let i = 0; i < accounts.length; i += readerBatchSize) {
      const group = accounts.slice(i, i + readerBatchSize);
      const [method, result] = await checkReaders(id, group, i === 0);
      if (method === 'range') return new Set(result);
      group.forEach((account, index) => {
        if (result[index] === 1) allowed.add(account);
      });
    }
    return allowed;
  }

  async function broadcast() {
    broadcasting = true;
    let sent = 0;
    try {
      for (const [batch, update] of broadcasts) {
        broadcasts.delete(batch);
        const { key } = update;
        const audience = audiences.get(key);
        if (!audience) continue;
        const members = audience.members ?? [audience];
        let allowed;
        if (update.restricted) {
          try {
            allowed = await permittedReaders(update.id, members);
            if (!allowed.size) continue;
          } catch (error) {
            log.error({ err: error }, 'Checking reaction readers');
            continue;
          }
        }
        const reactions = update.reactions.map(({ name, count, url, static_url, bytes, reactable }) => ({
          name, count, url, static_url,
          bytes: url && Number.isSafeInteger(bytes) && bytes > 0 ? bytes : undefined,
          reactable: typeof reactable === 'boolean' && count > 0 ? reactable : undefined,
        }));
        const payload = JSON.stringify({ reactions, seq: update.seq });
        for (const viewer of members) {
          if (!allowed || allowed.has(viewer.accountId)) viewer.deliver(key, update.id, payload);
          if (++sent === fanoutBatchSize) {
            sent = 0;
            await new Promise(resolve => setImmediate(resolve));
          }
        }
      }
    } finally {
      broadcasting = false;
    }
  }

  function receive(message) {
    if (!Array.isArray(message)) return;
    for (const post of message) {
      if (!Array.isArray(post) || !(post.length === 2 || (post.length === 3 && post[2] === 1))) continue;
      const [id, payload, flag] = post;
      const key = postKey(id);
      if (!audiences.has(key) || !Array.isArray(payload?.reactions)) continue;
      const { reactions, seq } = payload;
      if (typeof seq !== 'string' || !/^\d+$/.test(seq)) continue;
      const restricted = flag === 1;
      const batch = `${id}:${seq}`;
      const queued = broadcasts.get(batch);
      if (queued) {
        const latest = new Map(queued.reactions.map(row => [row.name, row]));
        for (const row of reactions) latest.set(row.name, row);
        queued.reactions = [...latest.values()];
        queued.restricted ||= restricted;
      } else {
        if (broadcasts.size === maxQueuedUpdates) broadcasts.delete(broadcasts.keys().next().value);
        broadcasts.set(batch, { id, key, reactions, seq, restricted });
      }
    }
    if (!broadcasting && broadcasts.size) void broadcast().catch(error => log.error({ err: error }, 'Delivering reaction updates'));
  }

  function listen() {
    if (listener || retry || !audiences.size) return;
    // Capture this attempt so a late callback cannot detach a newer subscription.
    const current = message => receive(message);
    listener = current;
    const ready = error => {
      if (listener !== current) return;
      if (!error) {
        retryDelay = 1000;
        return;
      }
      unsubscribe(channel, current);
      listener = undefined;
      log.error({ err: error }, 'Subscribing to reaction stream');
      retry = setTimeout(() => { retry = undefined; listen(); }, retryDelay);
      retry.unref();
      retryDelay = Math.min(retryDelay * 2, 30000);
    };
    try {
      subscribe(channel, current, error => queueMicrotask(() => ready(error)));
    } catch (error) {
      ready(error);
    }
  }

  function join(key, viewer) {
    const audience = audiences.get(key);
    if (!audience) audiences.set(key, viewer);
    else if (audience.members) audience.members.add(viewer);
    else audiences.set(key, { key, members: new Set([audience, viewer]) });
    listen();
  }

  function leave(key, viewer) {
    const audience = audiences.get(key);
    if (audience === viewer) audiences.delete(key);
    else if (audience?.members?.delete(viewer)) {
      if (audience.members.size === 1) audiences.set(key, audience.members.values().next().value);
    } else return;
    if (!audiences.size) {
      broadcasts.clear();
      clearTimeout(retry);
      retry = undefined;
      retryDelay = 1000;
      if (listener) unsubscribe(channel, listener);
      listener = undefined;
    }
  }

  return function open(accountId, send, writable = () => true) {
    const ids = new Set();
    const viewer = {
      accountId,
      deliver(key, id, payload) {
        if (ids.has(key) && writable()) send(id, 'update', payload);
      },
    };

    function forget(key) {
      if (ids.delete(key)) leave(key, viewer);
    }

    function start(group) {
      if (!Array.isArray(group) || group.length > maxWatches) return;
      for (const id of group) {
        const parsed = postKey(id);
        if (parsed === undefined) continue;
        const key = audiences.get(parsed)?.key ?? parsed;
        if (ids.has(key)) continue;
        if (ids.size >= maxWatches) forget(ids.values().next().value);
        ids.add(key);
        join(key, viewer);
      }
    }

    function clear() {
      for (const key of ids) leave(key, viewer);
      ids.clear();
    }

    return {
      start,
      stop(statusIds) {
        if (statusIds === undefined) return clear();
        if (!Array.isArray(statusIds) || statusIds.length > maxWatches) return;
        for (const id of statusIds) {
          const key = postKey(id);
          if (key !== undefined) forget(key);
        }
      },
      close: clear,
    };
  };
}
