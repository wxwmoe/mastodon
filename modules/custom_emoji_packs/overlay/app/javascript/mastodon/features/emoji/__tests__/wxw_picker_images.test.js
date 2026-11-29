import { createPickerImageLoader } from '../wxw_picker_images';

let loader, menu, intersect;
beforeEach(() => {
  vi.useFakeTimers();
  vi.stubGlobal('requestIdleCallback', callback => window.setTimeout(callback, 0));
  vi.stubGlobal('cancelIdleCallback', id => window.clearTimeout(id));
  vi.stubGlobal('IntersectionObserver', class {
    constructor(callback) { intersect = callback; }
    observe() {}
    unobserve() {}
    disconnect() {}
  });
  menu = document.createElement('div');
  menu.className = 'emoji-mart';
  menu.innerHTML = '<div><section><ul class="emoji-mart-category-list"></ul></section></div>';
  document.body.append(menu);
});
afterEach(() => {
  loader?.stop();
  menu.remove();
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

function start(count) {
  const scroll = menu.firstElementChild;
  const section = scroll.firstElementChild;
  scroll.getBoundingClientRect = () => ({ top: 0, bottom: 100, height: 100 });
  section.getBoundingClientRect = () => ({ top: 0, bottom: 200, height: 200 });
  const jobs = Array.from({ length: count }, (_, i) => {
    const image = document.createElement('img');
    image.className = 'lazy';
    image.dataset.src = `/emoji/${i}.png`;
    const job = { image };
    image.decode = vi.fn(() => new Promise((resolve, reject) => { job.resolve = resolve; job.reject = reject; }));
    const item = document.createElement('li');
    item.getBoundingClientRect = () => ({ top: 100 + i });
    item.append(image);
    section.querySelector('ul').append(item);
    return job;
  });
  loader = createPickerImageLoader({scroll, categories: ['custom'], categoryRefs: { 'category-0': { container: section, props: {} } }});
  loader.start();
  return jobs;
}

it('limits idle requests to four, shares sixteen slots with visible images and cancels both queues on close', async () => {
  const jobs = start(32);
  await vi.advanceTimersByTimeAsync(300);
  expect(jobs.filter(job => job.image.hasAttribute('src'))).toHaveLength(4);
  intersect(jobs.slice(8).map(({ image }) => ({ target: image, isIntersecting: true })));
  expect(jobs.filter(job => job.image.hasAttribute('src'))).toHaveLength(16);
  loader.stop();
  loader = undefined;
  await vi.runAllTimersAsync();
  expect(jobs.every(job => !job.image.hasAttribute('src'))).toBe(true);
});

it('warms one folded row from the catalog without mounting images and cancels it on close', async () => {
  const scroll = menu.firstElementChild;
  const section = scroll.firstElementChild;
  section.replaceChildren(document.createElement('button'));
  scroll.getBoundingClientRect = section.getBoundingClientRect = () => ({ top: 0, bottom: 100, height: 100 });
  const images = [];
  vi.stubGlobal('Image', class {
    constructor() {
      const image = document.createElement('img');
      image.decode = () => new Promise(() => {});
      images.push(image);
      return image;
    }
  });
  const emojis = Array.from({ length: 2000 }, (_, i) => ({ imageUrl: `/emoji/${i}.png` }));
  const group = { container: section, props: { grid: { columns: 6 }, emojis }, state: { expanded: false } };
  loader = createPickerImageLoader({ scroll, categories: ['custom'], categoryRefs: { 'category-0': group } });
  loader.start();
  await vi.advanceTimersByTimeAsync(300);
  expect(section.querySelector('img')).toBeNull();
  expect(images).toHaveLength(6);
  expect(images.filter(image => image.hasAttribute('src'))).toHaveLength(4);
  loader.stop();
  loader = undefined;
  expect(images.every(image => !image.hasAttribute('src'))).toBe(true);
});

it('loads new visible items first, then retries at one, two and four seconds and stops after three retries', async () => {
  const jobs = start(17);
  const [bad, ...rest] = jobs;
  const fallback = vi.fn();
  loader.watch(bad.image, fallback);
  intersect(jobs.map(({image}) => ({ target: image, isIntersecting: true })));
  expect(rest.at(-1).image.decode).not.toHaveBeenCalled();
  bad.reject();
  await vi.advanceTimersByTimeAsync(500);
  expect(rest.at(-1).image.decode).toHaveBeenCalledTimes(1);
  rest.forEach(job => job.resolve());
  await vi.advanceTimersByTimeAsync(490);
  expect(bad.image.decode).toHaveBeenCalledTimes(1);
  for (const [i,delay] of [20,2000,4000].entries()) {
    await vi.advanceTimersByTimeAsync(delay + 5);
    expect(bad.image.decode).toHaveBeenCalledTimes(i + 2);
    bad.reject();
    await vi.advanceTimersByTimeAsync(0);
  }
  await vi.runAllTimersAsync();
  expect(bad.image.decode).toHaveBeenCalledTimes(4);
  expect(fallback).toHaveBeenCalledTimes(1);
});

it('cancels a scheduled retry when the picker closes', async () => {
  const [bad] = start(1);
  intersect([{ target: bad.image, isIntersecting: true }]);
  bad.reject();
  await vi.advanceTimersByTimeAsync(200);
  loader.stop();
  loader = undefined;
  await vi.advanceTimersByTimeAsync(10000);
  expect(bad.image.decode).toHaveBeenCalledTimes(1);
});

it('stops retrying after a previously failed image loads', async () => {
  const [job] = start(1);
  const fallback = vi.fn();
  loader.watch(job.image, fallback);
  intersect([{ target: job.image, isIntersecting: true }]);
  job.reject();
  await vi.advanceTimersByTimeAsync(1010);
  expect(job.image.decode).toHaveBeenCalledTimes(2);
  job.resolve();
  await vi.advanceTimersByTimeAsync(10000);
  expect(job.image.decode).toHaveBeenCalledTimes(2);
  expect(fallback).not.toHaveBeenCalled();
});
