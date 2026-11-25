const VIEWPORT_GUTTER = 8;
const MAX_PREVIEW_SIZE = 200;

let previewSource: HTMLImageElement | null = null;
let previewImage: HTMLImageElement | null = null;
let suppressClickSource: HTMLImageElement | null = null;
let previewLifetime: AbortController | null = null;
let hoverBoundary: Element | null = null;

function clearPreview() {
  previewLifetime?.abort();
  previewLifetime = null;
  hoverBoundary = null;
  previewImage?.remove();
  previewImage = null;
  previewSource = null;
}

function showPreview(image: HTMLImageElement, source: HTMLImageElement) {
  if (
    previewImage !== image ||
    previewSource !== source ||
    !source.isConnected ||
    !image.hidden
  ) {
    return;
  }

  const viewportWidth = document.documentElement.clientWidth;
  const viewportHeight = document.documentElement.clientHeight;
  const availableWidth = viewportWidth - VIEWPORT_GUTTER * 2;
  const availableHeight = viewportHeight - VIEWPORT_GUTTER * 2;

  if (
    image.naturalWidth === 0 ||
    image.naturalHeight === 0 ||
    availableWidth <= 0 ||
    availableHeight <= 0
  ) {
    clearPreview();
    return;
  }

  const scale = Math.min(
    1,
    MAX_PREVIEW_SIZE / image.naturalWidth,
    MAX_PREVIEW_SIZE / image.naturalHeight,
    availableWidth / image.naturalWidth,
    availableHeight / image.naturalHeight,
  );
  const width = image.naturalWidth * scale;
  const height = image.naturalHeight * scale;
  const sourceRect = source.getBoundingClientRect();
  const left = Math.min(
    Math.max(
      sourceRect.left + sourceRect.width / 2 - width / 2,
      VIEWPORT_GUTTER,
    ),
    viewportWidth - VIEWPORT_GUTTER - width,
  );
  const top = Math.min(
    Math.max(
      sourceRect.top + sourceRect.height / 2 - height / 2,
      VIEWPORT_GUTTER,
    ),
    viewportHeight - VIEWPORT_GUTTER - height,
  );

  image.style.left = `${left}px`;
  image.style.top = `${top}px`;
  image.style.width = `${width}px`;
  image.style.height = `${height}px`;
  image.hidden = false;
  if (previewLifetime) {
    source.dispatchEvent(
      new CustomEvent('wxw:emoji-preview', {
        bubbles: true,
        detail: {
          image,
          signal: previewLifetime.signal,
          gutter: VIEWPORT_GUTTER,
          close: clearPreview,
          keepHoverOn: (element: Element) => {
            hoverBoundary = element;
          },
        },
      }),
    );
  }
}

function getPreviewSource(target: EventTarget | null) {
  if (
    !(target instanceof HTMLImageElement) ||
    !target.classList.contains('custom-emoji') ||
    // Both web renderers use plain font-size spans for MFM x2, x3 and x4.
    target.closest(
      '.emoji-mart, [data-wxw-emoji-preview="off"], .wxw-mfm-blur[data-revealed="false"], [data-wxw-emoji-preview="mfm"] span[style^="font-size:"]',
    ) !== null
  ) {
    return null;
  }

  return target;
}

function createPreview(target: HTMLImageElement) {
  const source = [target.dataset.original, target.currentSrc, target.src].find(
    Boolean,
  );
  if (!source) {
    return;
  }

  clearPreview();

  const image = new Image();
  image.className = 'custom-emoji-preview';
  image.alt = '';
  image.hidden = true;
  image.draggable = false;
  image.decoding = 'async';
  image.setAttribute('aria-hidden', 'true');

  previewSource = target;
  previewImage = image;
  previewLifetime = new AbortController();
  hoverBoundary = target;

  image.addEventListener(
    'load',
    () => {
      showPreview(image, target);
    },
    { once: true },
  );
  image.addEventListener(
    'error',
    () => {
      if (previewImage === image) {
        clearPreview();
      }
    },
    { once: true },
  );

  document.body.append(image);
  image.src = source;

  if (image.complete) {
    showPreview(image, target);
  }
}

export function setupCustomEmojiPreview() {
  const { pathname } = window.location;
  if (pathname === '/settings' || pathname.startsWith('/settings/')) return;

  document.addEventListener('pointerover', (event) => {
    const target = getPreviewSource(event.target);

    if (
      event.pointerType === 'touch' ||
      target === null ||
      target === previewSource
    ) {
      return;
    }

    createPreview(target);
  });

  document.addEventListener(
    'pointerdown',
    (event) => {
      if (event.pointerType !== 'touch') {
        return;
      }

      suppressClickSource = null;
      const target = getPreviewSource(event.target);
      if (
        target === null ||
        target.closest('.wxw-mfm-blur a[href], a[href] .wxw-mfm-blur')
      ) {
        clearPreview();
        return;
      }

      if (target === previewSource) {
        clearPreview();
        return;
      }

      event.preventDefault();
      event.stopPropagation();
      createPreview(target);
      suppressClickSource = target;
    },
    true,
  );

  document.addEventListener(
    'click',
    (event) => {
      const source = suppressClickSource;
      suppressClickSource = null;
      if (source === null || !event.composedPath().includes(source)) {
        return;
      }

      event.preventDefault();
      event.stopPropagation();
    },
    true,
  );

  document.addEventListener('pointerout', (event) => {
    if (
      event.pointerType !== 'touch' &&
      event.target instanceof Node &&
      hoverBoundary?.contains(event.target) &&
      !(
        event.relatedTarget instanceof Node &&
        hoverBoundary.contains(event.relatedTarget)
      )
    ) {
      clearPreview();
    }
  });
  document.addEventListener('pointercancel', () => {
    clearPreview();
    suppressClickSource = null;
  });
  document.addEventListener('scroll', clearPreview, {
    capture: true,
    passive: true,
  });
  window.addEventListener('resize', clearPreview, { passive: true });
}
