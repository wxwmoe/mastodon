function firstItemBelow(items, edge) {
  let start = 0;
  let end = items.length;
  while (start < end) {
    const middle = Math.floor((start + end) / 2);
    if (items[middle].getBoundingClientRect().top < edge) start = middle + 1;
    else end = middle;
  }
  return start;
}

// All visible images take priority over the next screen and one nearby folded row.
function nearbyImages(picker, foldedRow) {
  const view = picker.scroll.getBoundingClientRect();
  const next = view.bottom + view.height;
  const images = [];
  let closed;
  for (let index = 0; index < picker.categories.length; index++) {
    const group = picker.categoryRefs[`category-${index}`];
    const section = group?.container;
    if (!section) continue;
    const box = section.getBoundingClientRect();
    if (!box.height || box.bottom <= view.top) continue;
    if (box.top >= next) break;
    if (group.props.grid && !group.state.expanded) {
      if (!closed && group.props.emojis[0]?.imageUrl) closed = group;
      continue;
    }
    if (box.bottom <= view.bottom) continue;
    const items = section.querySelector('.emoji-mart-category-list')?.children;
    if (!items) continue;
    for (let i = firstItemBelow(items, view.bottom); i < items.length; i++) {
      if (items[i].getBoundingClientRect().top >= next) break;
      const image = items[i].querySelector('img[data-src]');
      if (image) images.push(image);
    }
  }
  return images.concat(foldedRow(closed));
}

const MAX_VISIBLE = 16;
const MAX_BACKGROUND = 4;
const RETRY_DELAYS = [1000, 2000, 4000];

export function createPickerImageLoader(picker) {
  const visible = new Set();
  const onScreen = new WeakSet();
  const pending = new Map();
  const retries = new Map();
  const onFailure = new WeakMap();
  const near = new Set();
  const idle = window.requestIdleCallback?.bind(window) ?? (fn => window.setTimeout(fn, 80));
  const cancelIdle = window.cancelIdleCallback?.bind(window) ?? window.clearTimeout.bind(window);
  let menu, timer, callback, retryTimer, nearby;
  let foldedGroup;
  let samples = [];
  let open = false;

  function foldedRow(group) {
    if (group === foldedGroup) return samples;
    for (const image of samples) {
      retries.delete(image);
      if (pending.delete(image)) image.removeAttribute('src');
    }
    foldedGroup = group;
    samples = (group?.props.emojis.slice(0, group.props.grid.columns) ?? []).map(emoji => {
      const image = new Image();
      image.dataset.src = emoji.imageUrl;
      return image;
    });
    return samples;
  }

  function available(image) {
    return image.isConnected || samples.includes(image);
  }

  const observer = new IntersectionObserver(entries => {
    if (!open) return;
    for (const { target: image, isIntersecting } of entries) {
      if (isIntersecting) {
        onScreen.add(image);
        if (!retries.has(image)) {
          if (pending.has(image)) image.fetchPriority = 'auto';
          else visible.add(image);
        }
      } else {
        onScreen.delete(image);
        visible.delete(image);
      }
    }
    loadVisible();
    scheduleIdle();
  });

  function load(image, priority, attempt = 0) {
    const url = image.dataset.src;
    if (!url || !available(image) || pending.has(image) || (!attempt && image.getAttribute('src') === url)) return;
    image.fetchPriority = priority;
    image.src = url;
    image.classList.remove('lazy');
    const decoding = image.decode();
    pending.set(image, decoding);

    function finish(ok) {
      if (pending.get(image) !== decoding) return;
      pending.delete(image);
      if (!ok && attempt < RETRY_DELAYS.length) {
        retries.set(image, { attempt: attempt + 1, due: Date.now() + RETRY_DELAYS[attempt] });
      } else {
        observer.unobserve(image);
        retries.delete(image);
        if (!ok) onFailure.get(image)?.();
      }
      loadVisible();
      scheduleIdle();
    }
    void decoding.then(() => finish(true), () => finish(false));
  }

  function loadVisible() {
    if (!open) return;
    for (const image of visible) {
      if (pending.size >= MAX_VISIBLE) break;
      visible.delete(image);
      load(image, 'auto');
    }
  }

  function retryHere(image) {
    return available(image) && !pending.has(image) && (onScreen.has(image) || near.has(image));
  }

  function scheduleIdle() {
    if (!open || document.hidden || visible.size || pending.size >= MAX_BACKGROUND || timer !== undefined || callback !== undefined) return;
    window.clearTimeout(retryTimer);
    if (nearby?.length === 0) {
      let next = Infinity;
      for (const [image, retry] of retries) {
        if (retryHere(image)) next = Math.min(next, retry.due);
      }
      if (next === Infinity) return;
      if (next > Date.now()) {
        retryTimer = window.setTimeout(scheduleIdle, next - Date.now());
        return;
      }
    }
    callback = idle(warm);
  }

  function warm() {
    callback = undefined;
    if (!open || document.hidden || visible.size) return;
    if (!nearby) {
      nearby = navigator.connection?.saveData ? [] : nearbyImages(picker, foldedRow);
      for (const image of nearby) near.add(image);
    }
    while (pending.size < MAX_BACKGROUND && nearby.length) {
      const image = nearby.shift();
      if (!retries.has(image)) load(image, 'low');
    }
    for (const [image, retry] of retries) {
      if (pending.size >= MAX_BACKGROUND) break;
      if (retry.due <= Date.now() && retryHere(image)) load(image, 'low', retry.attempt);
    }
    scheduleIdle();
  }

  function reschedule() {
    window.clearTimeout(timer);
    window.clearTimeout(retryTimer);
    if (callback !== undefined) cancelIdle(callback);
    callback = undefined;
    nearby = undefined;
    near.clear();
    timer = window.setTimeout(() => {
      timer = undefined;
      scheduleIdle();
    }, 180);
  }

  // React owns the tray and frequent items. Emoji Mart registers its category images directly with the same observer.
  function watch(image, failed) {
    if (failed) onFailure.set(image, failed);
    observer.observe(image);
    return () => {
      observer.unobserve(image);
      onFailure.delete(image);
      onScreen.delete(image);
      retries.delete(image);
      visible.delete(image);
      near.delete(image);
      if (pending.delete(image)) {
        image.removeAttribute('src');
        loadVisible();
        scheduleIdle();
      }
    };
  }

  function start() {
    open = true;
    menu = picker.scroll.closest('.emoji-mart');
    picker.scroll.addEventListener('scroll', reschedule, { passive: true });
    menu.addEventListener('click', reschedule);
    menu.addEventListener('input', reschedule);
    document.addEventListener('visibilitychange', reschedule);
    reschedule();
    loadVisible();
  }

  function stop() {
    open = false;
    window.clearTimeout(timer);
    window.clearTimeout(retryTimer);
    if (callback !== undefined) cancelIdle(callback);
    callback = timer = nearby = undefined;
    observer.disconnect();
    visible.clear();
    near.clear();
    retries.clear();
    for (const image of pending.keys()) image.removeAttribute('src');
    pending.clear();
    foldedRow(undefined);
    picker.scroll.removeEventListener('scroll', reschedule);
    menu.removeEventListener('click', reschedule);
    menu.removeEventListener('input', reschedule);
    document.removeEventListener('visibilitychange', reschedule);
  }

  return { observer, watch, start, stop };
}
