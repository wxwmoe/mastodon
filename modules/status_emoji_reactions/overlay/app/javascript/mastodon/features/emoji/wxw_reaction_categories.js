import { isCustomReaction } from './wxw_reaction_image';

export function visibleRecentReactions(recent, catalog, tray) {
  const trayNames = new Set(tray?.map(row => row.name));
  return recent.filter(({ name }) => !isCustomReaction(name) || Object.hasOwn(catalog, name) || trayNames.has(name));
}

export function limitTrayRows(group) {
  const viewport = group.parentElement;
  const measure = () => {
    let rows = 0;
    let bottom = -Infinity;
    let maxHeight = '';
    // Buttons of different heights overlap vertically within the same flex row.
    for (const button of group.children) {
      const bounds = button.getBoundingClientRect();
      if (bounds.top >= bottom && ++rows > 3) {
        maxHeight = `${bottom - group.getBoundingClientRect().top}px`;
        break;
      }
      bottom = Math.max(bottom, bounds.bottom);
    }
    viewport.style.maxBlockSize = maxHeight;
    viewport.toggleAttribute('data-scrollable', Boolean(maxHeight));
  };
  measure();
  const observer = new ResizeObserver(measure);
  observer.observe(group);
  return () => observer.disconnect();
}

// Emoji Mart owns the scroller and mounts its categories in batches.
export function mountReactionCategories(picker, setFrequentHost) {
  if (!picker) return undefined;
  const scroll = picker.scroll;
  const menu = scroll.closest('.emoji-picker-dropdown__menu');
  const panel = menu.parentElement;
  const matchComposerHeight = () => {
    // Measure the native menu with its current theme, font and viewport.
    panel.removeAttribute('data-wxw-reaction-sized');
    const height = menu.getBoundingClientRect().height;
    if (height > 0) {
      panel.style.setProperty('--wxw-reaction-picker-height', `${height}px`);
      panel.setAttribute('data-wxw-reaction-sized', '');
    }
  };
  matchComposerHeight();
  window.addEventListener('resize', matchComposerHeight);
  document.fonts?.addEventListener('loadingdone', matchComposerHeight);
  const frequent = document.createElement('div');
  frequent.className = 'wxw-reaction-frequent';
  scroll.prepend(frequent);
  setFrequentHost({ element: frequent, images: picker.images });
  return () => {
    window.removeEventListener('resize', matchComposerHeight);
    document.fonts?.removeEventListener('loadingdone', matchComposerHeight);
    frequent.remove();
    setFrequentHost(null);
  };
}
