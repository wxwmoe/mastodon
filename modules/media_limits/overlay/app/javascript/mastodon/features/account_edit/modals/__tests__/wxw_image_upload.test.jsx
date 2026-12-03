import { useEffect } from 'react';
import { IntlProvider } from 'react-intl';
import { Provider } from 'react-redux';
import { MemoryRouter } from 'react-router-dom';

import { configureStore } from '@reduxjs/toolkit';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { AxiosError } from 'axios';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';

import { apiPatchProfile } from '@/mastodon/api/accounts';
import { FocusTargetProvider } from '@/mastodon/components/navigation_focus_target';
import { errorsMiddleware } from '@/mastodon/store/middlewares/errors';

import { ImageUploadModal } from '../image_upload';

const bootstrap = vi.hoisted(() => ({ limits: undefined }));
vi.mock('@/mastodon/initial_state', async original => ({
  ...await original(), get profileImageLimits() { return bootstrap.limits; },
}));
vi.mock('@/mastodon/api/accounts', async original => ({ ...await original(), apiPatchProfile: vi.fn() }));
vi.mock('@/mastodon/actions/accounts', async original => ({ ...await original(), fetchAccount: () => ({ type: 'test/fetch' }) }));
vi.mock('react-easy-crop', () => ({
  default: ({ aspect, onCropComplete, onCropChange, onInteractionStart, onZoomChange }) => {
    useEffect(() => { onCropComplete({}, { x: 0, y: 20, width: 300, height: 100 }); }, [onCropComplete]);
    return <>
      <button onClick={() => {
        onInteractionStart?.();
        onCropChange({ x: 0, y: 5 });
        onCropComplete({}, { x: 0, y: 25, width: 300, height: 100 });
      }}>Move crop</button>
      <button onClick={() => {
        onZoomChange(1.6);
        onCropComplete({}, { x: 40, y: 35, width: 96, height: 96 / aspect });
      }}>Pinch zoom</button>
    </>;
  },
}));

let dimensions;
const drawImage = vi.fn();
beforeEach(() => {
  bootstrap.limits = { avatar: 8388608, header: 8388608, pixels: 33177600, gif_pixels: 921600 };
  dimensions = [300, 150];
  drawImage.mockClear();
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({ drawImage });
  vi.stubGlobal('Image', class {
    naturalWidth = dimensions[0];
    naturalHeight = dimensions[1];
    set src(value) { this.url = value; queueMicrotask(() => this.onload?.()); }
    get src() { return this.url; }
  });
  vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:preview');
  vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {});
  apiPatchProfile.mockResolvedValue({ id: '1', fields: [], featured_tags: [] });
});
afterEach(() => { cleanup(); vi.unstubAllGlobals(); vi.restoreAllMocks(); apiPatchProfile.mockReset(); });

function open(location = 'header', locale = 'en', messages) {
  const alerts = [];
  const store = configureStore({
    reducer: (state = { profileEdit: {}, server: { server: {} } }, action) => {
      if (action.type === 'alerts/show') alerts.push(action.payload);
      return state;
    },
    middleware: (defaults) => defaults({ serializableCheck: false }).concat(errorsMiddleware),
  });
  const close = vi.fn();
  const { container } = render(<Provider store={store}><IntlProvider locale={locale} messages={messages}><MemoryRouter><FocusTargetProvider>
    <ImageUploadModal location={location} onClose={close} />
  </FocusTargetProvider></MemoryRouter></IntlProvider></Provider>);
  const choose = (file) => act(async () => fireEvent.change(container.querySelector('input[type=file]'), { target: { files: [file] } }));
  return { close, choose, alerts, container };
}

const click = (name) => act(async () => fireEvent.click(screen.getByRole('button', { name })));

const translations = import.meta.glob('../../../../locales/{en,ja,zh-CN,zh-HK,zh-TW}.json', { import: 'default' });
it.each([
  ['en', 'Choose an avatar', 'Choose a cover photo', 'centered square'],
  ['ja', 'アイコンを選択', 'ヘッダー画像を選択', '中央'],
  ['zh-CN', '选择头像', '选择横幅', '居中'],
  ['zh-HK', '選擇頭像', '選擇橫幅', '居中'],
  ['zh-TW', '選擇頭像', '選擇橫幅', '中央'],
])('shows the file requirements and the output sizes on separate lines in %s', async (locale, avatar, header, center) => {
  const localized = await translations[`../../../../locales/${locale}.json`]();
  expect(localized['account_edit.upload_modal.profile_limits']).toBeTruthy();
  const messages = { ...await translations['../../../../locales/en.json'](), ...localized };
  for (const [location, heading] of [['avatar', avatar], ['header', header]]) {
    const { container } = open(location, locale, messages);
    expect(screen.getByRole('heading', { name: heading }).tagName).toBe('H2');
    const lines = container.querySelector('p').innerHTML.split('<br>');
    expect(lines).toHaveLength(2);
    expect(lines[0]).toMatch(/JPG.*PNG.*GIF.*WebP.*8 MiB/);
    if (location === 'avatar') {
      expect(lines[1]).toContain('800 × 800');
      expect(lines[1]).toContain(center);
      expect(lines[1]).not.toContain('3000');
    } else {
      expect(lines[1]).toMatch(/3:1.*3000 × 1000/);
      expect(lines[1]).not.toContain('800');
    }
    cleanup();
  }
});

it.each([true, false])('uploads the original file and sends a crop only after interaction (%s)', async (move) => {
  const { choose, close } = open();
  const file = new File(['original bytes'], 'indexed.png', { type: 'image/png' });
  await choose(file);
  if (move) await click('Move crop');
  await click('Next');
  await click('Done');
  const form = apiPatchProfile.mock.calls[0][0];
  expect(form.get('header')).toBe(file);
  expect([...form.keys()].filter(key => key.startsWith('wxw_'))).toHaveLength(move ? 4 : 0);
  if (move) expect(form.get('wxw_header_crop[y]')).toBe('25');
  expect(close).toHaveBeenCalledOnce();
});

it.each(['avatar', 'header'])('submits the %s crop after a zoom without an interaction-start event', async (location) => {
  const { choose, container } = open(location);
  const file = new File(['original'], 'photo.png', { type: 'image/png' });
  await choose(file);
  await click('Pinch zoom');
  await click('Next');
  const { width, height } = container.querySelector('canvas');
  expect(drawImage).toHaveBeenCalledWith(expect.objectContaining({ src: 'blob:preview' }), 40, 35, 96, location === 'avatar' ? 96 : 32, 0, 0, width, height);
  await click('Done');
  const form = apiPatchProfile.mock.calls[0][0];
  expect(form.get(location)).toBe(file);
  const box = ['x', 'y', 'width', 'height'].map(key => form.get(`wxw_${location}_crop[${key}]`));
  expect(box).toEqual(['40', '35', '96', location === 'avatar' ? '96' : '32']);
});

it.each([
  ['avatar', [300, 150], [75, 0, 150, 150], [150, 150]],
  ['avatar', [150, 300], [0, 75, 150, 150], [150, 150]],
  ['header', [1200, 200], [0, 0, 1200, 200], [600, 100]],
])('previews the untouched %s and submits the original without crop coordinates', async (location, size, sourceArea, previewSize) => {
  dimensions = size;
  const { choose, container } = open(location);
  const original = new File(['image'], 'original.png', { type: 'image/png' });
  await choose(original);
  expect(screen.getByText(location === 'avatar' ? /centered by default/ : /keep the whole image/)).toBeTruthy();
  await click('Next');
  const { width, height } = container.querySelector('canvas');
  expect([width, height]).toEqual(previewSize);
  expect(drawImage).toHaveBeenCalledWith(expect.objectContaining({ src: 'blob:preview' }), ...sourceArea, 0, 0, width, height);
  await click('Done');
  const form = apiPatchProfile.mock.calls[0][0];
  expect(form.get(location)).toBe(original);
  expect([...form.keys()].filter(key => key.startsWith('wxw_'))).toEqual([]);
});

it.each(['avatar', 'header'])('confirms PNG and WebP as still images and keeps GIF animated for %s', async (location) => {
  for (const type of ['image/png', 'image/webp', 'image/gif']) {
    const { choose, container } = open(location);
    await choose(new File(['original'], 'picture', { type }));
    if (type === 'image/gif') {
      const image = container.querySelector('svg image');
      expect(image.getAttribute('href')).toBe('blob:preview');
      expect(image.ownerSVGElement.getAttribute('viewBox')).toBe(location === 'avatar' ? '75 0 150 150' : '0 0 300 150');
      expect(drawImage).not.toHaveBeenCalled();
    } else {
      await click('Next');
      expect(container.querySelector('canvas')).toBeTruthy();
      expect(drawImage).toHaveBeenCalledOnce();
    }
    cleanup();
    drawImage.mockClear();
  }
});

it.each(['', 'metadata after IEND'])('previews the embedded APNG cover while preserving the full upload (trailer %j)', async trailer => {
  // A green default image followed by independent red and blue animation frames.
  const decode = text => Uint8Array.from(atob(text), char => char.charCodeAt(0));
  const original = new File([decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAAXNSR0IArs4c6QAAAAhhY1RMAAAAAgAAAADzjZNwAAAADUlEQVR42mNg+M8ARAAHAAH/v/VSwQAAABpmY1RMAAAAAAAAAAIAAAABAAAAAAAAAAAAAQAEAADzt5tzAAAAEWZkQVQAAAABeNpj+M/AAEQACP4B/3at4EUAAAAaZmNUTAAAAAIAAAACAAAAAQAAAAAAAAAAAAEABAAAHiFImgAAABFmZEFUAAAAA3jaY2Bg+A9EAAUCAf+QdsuAAAAAAElFTkSuQmCC'), trailer], 'cover.png', { type: 'image/png' });
  const still = decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAAXNSR0IArs4c6QAAAA1JREFUeNpjYPjPAEQABwAB/7/1UsEAAAAASUVORK5CYII=');
  const { choose } = open();
  await choose(original);
  await screen.findByRole('button', { name: 'Next' });
  const preview = URL.createObjectURL.mock.lastCall[0];
  expect(new Uint8Array(await preview.arrayBuffer())).toEqual(still);
  await click('Next');
  await click('Done');
  expect(apiPatchProfile.mock.calls[0][0].get('header')).toBe(original);
});

it('rejects oversized files before decoding and checks the GIF and static pixel limits', async () => {
  const { choose, alerts } = open();
  await choose(new File([new Uint8Array(8388609)], 'large.png', { type: 'image/png' }));
  expect(URL.createObjectURL).not.toHaveBeenCalled();
  for (const [type, size] of [['image/gif', [1281, 720]], ['image/png', [7681, 4320]]]) {
    dimensions = size;
    await choose(new File(['image'], 'large', { type }));
  }
  expect(alerts.map(({ message, values }) => [message.id, values.limit])).toEqual([
    ['account_edit.upload_modal.size_limit', 8],
    ['account_edit.upload_modal.gif_pixel_limit', 921600],
    ['account_edit.upload_modal.pixel_limit', 33177600],
  ]);
  expect(apiPatchProfile).not.toHaveBeenCalled();
});

it.each(['avatar', 'header'])('explains an oversized processed %s and keeps the draft for retry', async (location) => {
  const { choose, close, alerts } = open(location);
  dimensions = [1280, 720];
  await choose(new File([new Uint8Array(8388608)], 'ok.gif', { type: 'image/gif' }));
  fireEvent.change(screen.getByRole('textbox'), { target: { value: 'description' } });
  const data = { details: { [`${location}_file_size`]: [{ error: 'ERR_LESS_THAN_OR_EQUAL_TO' }] } };
  apiPatchProfile.mockRejectedValueOnce(new AxiosError('Upload rejected', undefined, undefined, undefined, { status: 422, data }));
  await click('Done');
  expect(alerts).toEqual([{ message: expect.objectContaining({ id: 'account_edit.upload_modal.processed_size_limit' }), values: { limit: 8 } }]);
  expect(close).not.toHaveBeenCalled();
  expect(screen.getByRole('textbox').value).toBe('description');
  await click('Done');
  expect(apiPatchProfile.mock.calls[1][0].get(`${location}_description`)).toBe('description');
  expect(close).toHaveBeenCalledOnce();
});

it('uses the server message for an unrelated validation failure', async () => {
  const { choose, close, alerts } = open();
  await choose(new File(['image'], 'header.gif', { type: 'image/gif' }));
  const data = { error: 'Invalid description', details: { header_description: [{ error: 'ERR_TOO_LONG' }] } };
  apiPatchProfile.mockRejectedValueOnce(new AxiosError('Upload rejected', undefined, undefined, undefined, { status: 422, data }));
  await click('Done');
  expect(alerts).toEqual([{ title: '422', message: data.error }]);
  expect(close).not.toHaveBeenCalled();
});

it('still rejects an oversized original when older bootstrap data lacks image limits', async () => {
  bootstrap.limits = undefined;
  const { choose, alerts, container } = open();
  expect(container.querySelector('p').innerHTML).toMatch(/8 MiB\.<br>.*3:1/);
  await choose(new File([new Uint8Array(8388609)], 'large.png', { type: 'image/png' }));
  expect(alerts).toEqual([{ message: expect.objectContaining({ id: 'account_edit.upload_modal.size_limit' }), values: { limit: 8 } }]);
  expect(URL.createObjectURL).not.toHaveBeenCalled();
});
