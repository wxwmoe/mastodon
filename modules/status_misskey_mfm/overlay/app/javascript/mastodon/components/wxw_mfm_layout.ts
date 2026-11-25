// CSS transforms affect painting, but the line box needs the bounds of the whole effect.
function footprint(
  effect: HTMLElement,
  name: string,
  width: number,
  height: number,
) {
  let w = width;
  let h = height;
  let dx = 0;
  let dy = 0;
  const arg = (key: string, fallback: number) => {
    const value = parseFloat(effect.style.getPropertyValue('--wxw-mfm-' + key));
    return Number.isFinite(value) ? value : fallback;
  };
  switch (name) {
    case 'rotate': {
      const radians = (arg('deg', 90) * Math.PI) / 180;
      const c = Math.abs(Math.cos(radians));
      const s = Math.abs(Math.sin(radians));
      w = width * c + height * s;
      h = height * c + width * s;
      break;
    }
    case 'scale':
      w *= Math.abs(arg('x', 1));
      h *= Math.abs(arg('y', 1));
      break;
    case 'position': {
      const em = parseFloat(getComputedStyle(effect).fontSize);
      dx = arg('x', 0) * em;
      dy = arg('y', 0) * em;
      w += Math.abs(dx);
      h += Math.abs(dy);
      break;
    }
    case 'spin': {
      const x = effect.classList.contains('wxw-mfm-spin-x');
      if (x || effect.classList.contains('wxw-mfm-spin-y')) {
        const axis = x ? height : width;
        // Keep the rotating edge in front of the perspective plane, even for long lines.
        const distance = Math.max(128, axis);
        effect.style.setProperty(
          '--wxw-mfm-perspective',
          String(distance) + 'px',
        );
        const r = axis / (2 * distance);
        const along = Math.sqrt(1 - r * r);
        w /= x ? 1 - r : along;
        h /= x ? along : 1 - r;
      } else {
        w = h = Math.hypot(width, height);
      }
      break;
    }
    case 'jelly':
      w *= 1.25;
      h *= 1.25;
      break;
    case 'tada':
    case 'shake': {
      const radians = ((name === 'tada' ? 2 : 12) * Math.PI) / 180;
      const extent = (a: number, b: number) => {
        const t = Math.min(radians, Math.atan2(b, a));
        return a * Math.cos(t) + b * Math.sin(t);
      };
      w = extent(width, height);
      h = extent(height, width);
      if (name === 'tada') {
        w *= 1.09;
        h *= 1.09;
      } else {
        // Shake moves between -3 and +2 pixels on both axes.
        w += 5;
        h += 5;
        dx = -1;
        dy = -1;
      }
      break;
    }
    case 'bounce':
    case 'jump':
      if (name === 'bounce') w *= 1.5;
      h += 16;
      dy = -16;
      break;
    case 'twitch':
      w += 19;
      h += 17;
      dx = -1;
      dy = -3;
      break;
  }
  return { w, h, left: (w - width - dx) / 2, top: (h - height - dy) / 2 };
}

export function observeMfmLayout(root: HTMLElement, animated: boolean) {
  // Inner canvases contribute their reserved space to the outer effect.
  const items = Array.from(
    root.querySelectorAll<HTMLElement>('.wxw-mfm-canvas'),
  )
    .reverse()
    .flatMap((canvas) => {
      const effect = canvas.firstElementChild;
      const name = canvas.dataset.wxwMfmCanvas ?? '';
      if (
        !(effect instanceof HTMLElement) ||
        (!animated && !['rotate', 'position', 'scale'].includes(name))
      )
        return [];
      const line =
        canvas.closest<HTMLElement>('div, blockquote, li, td') ?? root;
      return [{ canvas, effect, name, line }];
    });
  if (!items.length) return;

  function layout() {
    const widths = new Map<HTMLElement, number>();
    for (const { canvas, effect, name, line } of items) {
      let available = widths.get(line);
      if (available === undefined) {
        const style = getComputedStyle(line);
        available =
          line.clientWidth -
          parseFloat(style.paddingLeft) -
          parseFloat(style.paddingRight);
        widths.set(line, available);
      }
      if (!(available > 0)) continue;
      canvas.dataset.sized = '';
      canvas.style.setProperty('--wxw-mfm-line', String(available) + 'px');
      // Computed dimensions are fractional CSS pixels and exclude all transforms.
      const css = getComputedStyle(effect);
      const width = parseFloat(css.width);
      const height = parseFloat(css.height);
      const { w, h, left, top } = footprint(effect, name, width, height);
      const fit = w > available ? available / w : 1;
      const originY = name === 'bounce' ? height : height / 2;
      canvas.style.width =
        String(Math.min(available, Math.ceil(w * fit))) + 'px';
      canvas.style.height = String(Math.ceil(h * fit)) + 'px';
      effect.style.left = String(fit * left + ((fit - 1) * width) / 2) + 'px';
      effect.style.top = String(fit * top + (fit - 1) * originY) + 'px';
      effect.style.scale = String(fit);
    }
  }

  layout();
  let frame = 0;
  const lines = new Set(items.map((item) => item.line));
  const previous = new WeakMap<Element, string>();
  const observer = new ResizeObserver((entries) => {
    let changed = false;
    for (const { target, contentRect } of entries) {
      const size = lines.has(target as HTMLElement)
        ? String(contentRect.width)
        : String(contentRect.width) + '/' + String(contentRect.height);
      if (previous.get(target) !== size) {
        previous.set(target, size);
        changed = true;
      }
    }
    if (changed && !frame)
      frame = requestAnimationFrame(() => {
        frame = 0;
        layout();
      });
  });
  for (const line of lines) observer.observe(line);
  for (const { effect } of items) observer.observe(effect);
  return () => {
    cancelAnimationFrame(frame);
    observer.disconnect();
    for (const { canvas, effect } of items) {
      delete canvas.dataset.sized;
      canvas.removeAttribute('style');
      effect.style.removeProperty('scale');
      effect.style.removeProperty('left');
      effect.style.removeProperty('top');
    }
  };
}
