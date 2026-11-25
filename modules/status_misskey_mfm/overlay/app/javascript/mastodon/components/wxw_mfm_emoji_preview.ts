import { observeMfmLayout } from './wxw_mfm_layout';

interface PreviewDetail {
  image: HTMLImageElement;
  signal: AbortSignal;
  gutter: number;
  close: () => void;
  keepHoverOn: (element: Element) => void;
}

export function observeMfmEmojiPreview(
  root: HTMLElement,
  sparkle: (host: HTMLElement) => () => void,
) {
  let close: PreviewDetail['close'] | undefined;
  function open(event: Event) {
    const source = event.target;
    if (!(source instanceof HTMLImageElement)) return;
    const ancestors: HTMLElement[] = [];
    for (
      let el = source.parentElement;
      el && el !== root;
      el = el.parentElement
    ) {
      if (
        el.matches(
          '.wxw-mfm-canvas, .wxw-mfm-canvas > span, .wxw-mfm-flip, .wxw-mfm-rainbow, .wxw-mfm-sparkle',
        )
      )
        ancestors.push(el);
    }
    if (
      !ancestors.some(
        (el) =>
          el.matches('.wxw-mfm-sparkle') ||
          getComputedStyle(el).animationName.startsWith('wxw-mfm-'),
      )
    )
      return;

    const detail = (event as CustomEvent<PreviewDetail>).detail;
    const layer = document.createElement('div');
    layer.className = 'wxw-mfm-root wxw-mfm-emoji-preview';
    layer.style.inset = `${detail.gutter}px`;
    layer.style.fontSize = getComputedStyle(source).fontSize;
    const frame = document.createElement('span');
    const cleanups: (() => void)[] = [];
    const effects = new Map<HTMLElement, HTMLElement>();
    let content: HTMLElement = detail.image;
    for (const el of ancestors) {
      const copy = el.cloneNode(false) as HTMLElement;
      if (copy.matches('.wxw-mfm-canvas')) {
        delete copy.dataset.sized;
        copy.removeAttribute('style');
      } else {
        for (const property of ['left', 'top', 'scale'])
          copy.style.removeProperty(property);
        effects.set(el, copy);
      }
      copy.append(content);
      if (copy.matches('.wxw-mfm-sparkle')) {
        const stars = document.createElement('span');
        stars.className = 'wxw-mfm-stars';
        copy.append(stars);
        cleanups.push(sparkle(stars));
      }
      content = copy;
    }
    frame.append(content);
    layer.append(frame);
    layer.setAttribute('aria-hidden', 'true');
    document.body.append(layer);
    const layout = observeMfmLayout(layer, true);
    if (layout) cleanups.push(layout);
    for (const [original, copy] of effects) {
      const animation = original.getAnimations()[0];
      const preview = copy.getAnimations()[0];
      if (preview && animation?.startTime != null)
        preview.startTime = animation.startTime;
    }

    const anchor = source.getBoundingClientRect();
    const position = () => {
      const scale = Math.min(
        1,
        layer.clientWidth / frame.offsetWidth,
        layer.clientHeight / frame.offsetHeight,
      );
      const width = frame.offsetWidth * scale;
      const height = frame.offsetHeight * scale;
      frame.style.scale = String(scale);
      const left = anchor.left + anchor.width / 2 - detail.gutter - width / 2;
      const top = anchor.top + anchor.height / 2 - detail.gutter - height / 2;
      frame.style.left = `${Math.max(0, Math.min(left, layer.clientWidth - width))}px`;
      frame.style.top = `${Math.max(0, Math.min(top, layer.clientHeight - height))}px`;
    };
    position();
    const resize = new ResizeObserver(position);
    resize.observe(frame);
    detail.keepHoverOn(ancestors[ancestors.length - 1] ?? source);
    close = detail.close;
    detail.signal.addEventListener(
      'abort',
      () => {
        resize.disconnect();
        for (const cleanup of cleanups) cleanup();
        layer.remove();
        close = undefined;
      },
      { once: true },
    );
  }

  root.addEventListener('wxw:emoji-preview', open);
  return () => {
    root.removeEventListener('wxw:emoji-preview', open);
    close?.();
  };
}
