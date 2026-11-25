export const maxReactionSubscriptions = 1536;
export const reactionPageSize = 20;

type TimelineListener = (ids: string[], live: boolean) => void;
const timelines = new Map<string, Set<TimelineListener>>();

export function listenToReactionTimeline(timeline: string, listener: TimelineListener, onEmpty: () => void) {
  const listeners = timelines.get(timeline) ?? new Set<TimelineListener>();
  timelines.set(timeline, listeners);
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
    if (!listeners.size) queueMicrotask(() => {
      if (listeners.size || timelines.get(timeline) !== listeners) return;
      timelines.delete(timeline);
      onEmpty();
    });
  };
}

export function receiveTimelineStatuses(timeline: string, statuses: { id: string; reblog?: { id: string } | null }[], live = false) {
  const listeners = timelines.get(timeline);
  if (!listeners?.size || !statuses.length) return;
  const ids = statuses.map(status => status.reblog?.id ?? status.id);
  for (const listener of listeners) listener(ids, live);
}

export function createReactionSubscriptions(send: (frame: string) => void, onEvict?: (id: string) => void, visible?: () => Iterable<string>) {
  const wanted = new Set<string>();
  const sent = new Set<string>();
  const pageIds = new Set<string>();
  let restoring = false;
  let timer: ReturnType<typeof setTimeout> | undefined;

  function evict(id: string) {
    wanted.delete(id);
    sent.delete(id);
    onEvict?.(id);
  }

  function flush() {
    clearTimeout(timer);
    timer = undefined;
    const stream = 'wxw:reactions';
    const remove = Array.from(sent).filter(id => !wanted.has(id));
    if (remove.length) {
      send(JSON.stringify({ type: 'unsubscribe', stream, statuses: remove.length === sent.size ? undefined : remove }));
      for (const id of remove) sent.delete(id);
    }
    const pending = Array.from(wanted).filter(id => !sent.has(id));
    let add = pending;
    const keep = sent.size + pending.length > maxReactionSubscriptions
      ? new Set([...pageIds, ...(visible?.() ?? [])].filter(id => wanted.has(id)).slice(-maxReactionSubscriptions))
      : undefined;
    if (keep) {
      // A large cached page must fit alongside the visible posts already on the socket.
      let excess = pending.length - maxReactionSubscriptions;
      for (const id of keep) if (sent.has(id)) excess++;
      if (excess > 0) {
        add = pending.filter(id => {
          if (excess <= 0 || keep.has(id)) return true;
          excess--;
          evict(id);
          return false;
        });
      }
    }
    // Match server FIFO order, including neighbours displaced while restoring a page.
    const fifo = sent.values();
    for (const id of add) {
      const oldest = sent.size === maxReactionSubscriptions ? fifo.next().value : undefined;
      if (oldest !== undefined) {
        if (keep?.has(oldest)) {
          sent.delete(oldest);
          add.push(oldest);
        } else evict(oldest);
      }
      sent.add(id);
    }
    let frame: string[] = [];
    let limit = maxReactionSubscriptions;
    const sendFrame = () => {
      send(JSON.stringify({ type: 'subscribe', stream, statuses: frame }));
      frame = [];
      limit = maxReactionSubscriptions;
    };
    for (const id of add) {
      if (restoring && pageIds.has(id)) {
        if (frame.length >= reactionPageSize) sendFrame();
        limit = reactionPageSize;
      }
      frame.push(id);
      if (frame.length === limit) sendFrame();
    }
    if (frame.length) sendFrame();
    pageIds.clear();
    restoring = false;
  }

  return {
    flush,
    hasSent: (id: string) => sent.has(id),
    protectPage(ids: string[], added: boolean) {
      if (timer === undefined) return;
      for (const id of ids) pageIds.add(id);
      restoring ||= added;
    },
    subscribe(id: string) {
      if (wanted.has(id)) return;
      wanted.add(id);
      timer ??= setTimeout(flush, 100);
    },
    unsubscribe(id: string) {
      if (!wanted.delete(id)) return;
      timer ??= setTimeout(flush, 100);
    },
    reset() {
      clearTimeout(timer);
      timer = undefined;
      wanted.clear();
      sent.clear();
      pageIds.clear();
      restoring = false;
    },
  };
}
