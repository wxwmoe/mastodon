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
  setFrequentHost(frequent);
  const addToggles = () => {
    for (const category of scroll.children) {
      if (category === frequent) continue;
      const heading = category.querySelector('.emoji-mart-category-label');
      if (!heading || heading.dataset.name === 'Search' || heading.querySelector('button')) continue;
      const button = document.createElement('button');
      button.type = 'button';
      button.className = 'wxw-reaction-category-toggle';
      button.setAttribute('aria-label', category.getAttribute('aria-label'));
      button.setAttribute('aria-expanded', 'false');
      heading.append(button);
    }
    picker.updateCategoriesSize();
  };
  const onClick = (event) => {
    const button = event.target.closest('.wxw-reaction-category-toggle');
    if (!button) return;
    button.setAttribute('aria-expanded', String(button.getAttribute('aria-expanded') === 'false'));
    picker.updateCategoriesSize();
    picker.handleScroll();
  };
  addToggles();
  const observer = new MutationObserver(addToggles);
  observer.observe(scroll, { childList: true });
  scroll.addEventListener('click', onClick);
  return () => {
    window.removeEventListener('resize', matchComposerHeight);
    document.fonts?.removeEventListener('loadingdone', matchComposerHeight);
    observer.disconnect();
    scroll.removeEventListener('click', onClick);
    frequent.remove();
    setFrequentHost(null);
  };
}
