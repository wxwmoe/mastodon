import type { AxiosError, AxiosInstance } from 'axios';

interface Choice {
  own: string | null;
  revision: number;
  seq?: string;
  legacy_favourite?: true;
  reactions?: { name: string; count: number; url?: string; static_url?: string; bytes?: number; reactable?: boolean }[];
}

interface Read {
  start: number;
  changes?: Map<string, Choice>;
}

let revision = 0;
const pending = new Set<Read>();
const requests = new WeakMap<object, Read>();
const snapshots = new WeakMap<object, Read>();

export function confirmReaction(id: string, own: string | null, receipt?: Pick<Choice, 'seq' | 'reactions' | 'legacy_favourite'>) {
  // An echo still confirms the selection against reads that started before it.
  const choice = { own, revision: ++revision, ...receipt };
  for (const read of pending) {
    const last = read.changes?.get(id)?.seq;
    if (!last || !choice.seq || BigInt(choice.seq) >= BigInt(last)) (read.changes ??= new Map()).set(id, choice);
  }
  return choice.revision;
}

export function reactionRead(rows: object | undefined, id: string) {
  const read = rows && snapshots.get(rows);
  return { start: read?.start ?? 0, choice: read?.changes?.get(id) };
}

function markSnapshots(data: unknown, read: Read) {
  if (!data || typeof data !== 'object') return;
  if ('wxw_reaction_seq' in data && 'wxw_reactions' in data && Array.isArray(data.wxw_reactions)) {
    snapshots.set(data.wxw_reactions, read);
    // Nested originals can also have their own summary.
    if ('reblog' in data) markSnapshots(data.reblog, read);
    if ('quote' in data) markSnapshots(data.quote, read);
  } else if ('seq' in data && 'reactions' in data && Array.isArray(data.reactions)) {
    snapshots.set(data.reactions, read);
  } else {
    for (const child of Object.values(data)) markSnapshots(child, read);
  }
}

export function parseReactionResponse(text: string, config: object): unknown {
  const data: unknown = JSON.parse(text);
  const read = requests.get(config);
  if (read && (read.start || read.changes) && (text.includes('"wxw_reaction_seq"') || text.includes('"seq"'))) {
    markSnapshots(data, read);
  }
  return data;
}

export function trackReactionRequests(api: AxiosInstance) {
  api.interceptors.request.use(config => {
    const read = { start: revision };
    requests.set(config, read);
    pending.add(read);
    return config;
  }, undefined, { synchronous: true });

  function finish(config?: object) {
    const read = config && requests.get(config);
    if (config && read) {
      pending.delete(read);
      requests.delete(config);
    }
  }
  api.interceptors.response.use(response => {
    finish(response.config);
    return response;
  }, (error: AxiosError) => {
    finish(error.config);
    return Promise.reject(error);
  });
}
