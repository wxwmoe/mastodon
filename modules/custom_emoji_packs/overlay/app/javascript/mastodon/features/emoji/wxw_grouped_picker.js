import Picker from 'emoji-mart/dist-es/components/picker/nimble-picker';

import { initialState } from '@/mastodon/initial_state';

import { createPickerImageLoader } from './wxw_picker_images';

const isCustom = ({ id }) => id === 'custom' || id.startsWith('custom-');

export default class GroupedPicker extends Picker {
  constructor(props) {
    super(props);
    this.images = createPickerImageLoader(this);

    const meta = initialState?.meta;
    const samples = new Set(meta?.wxw_emoji_favorite_samples);
    const favorites = new Set();
    this.mode = meta?.wxw_emoji_group_expansion ?? 'auto';
    for (const category of this.categories.filter(isCustom)) {
      this.customAnchor ??= category;
      category.anchor = category === this.customAnchor;
      if (samples.size && category.emojis.some(emoji => samples.has(emoji.id))) favorites.add(category.id);
    }
    this.favorites = favorites;
  }

  componentDidMount() {
    super.componentDidMount();
    this.updateCategoriesSize();
    this.images.start();
  }

  componentWillUnmount() {
    this.images.stop();
    super.componentWillUnmount();
  }

  setCategoryRef(name, component) {
    super.setCategoryRef(name, component);
    if (!component) return;
    if (component.imageObserver !== this.images.observer) {
      component.imageObserver.disconnect();
      component.imageObserver = this.images.observer;
      component.addLazyloadObserver();
    }
    if (['recent', 'search'].includes(component.props.id)) return;
    const section = component.container;
    const label = section.querySelector('.emoji-mart-category-label');
    if (label.querySelector('button')) return;

    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'wxw-emoji-category-toggle';
    button.setAttribute('aria-label', section.getAttribute('aria-label'));
    const expanded = this.mode === 'expanded' ||
      (this.mode === 'auto' && (this.favorites.size === 0 || this.favorites.has(component.props.id)));
    button.setAttribute('aria-expanded', String(expanded));
    label.append(button);
    button.onclick = () => {
      button.setAttribute('aria-expanded', String(button.getAttribute('aria-expanded') === 'false'));
      this.updateCategoriesSize();
      this.handleScroll();
    };
  }

  handleAnchorClick(category, index) {
    const button = this.categoryRefs[`category-${index}`]?.container.querySelector('.wxw-emoji-category-toggle');
    if (button?.getAttribute('aria-expanded') === 'false') button.click();
    super.handleAnchorClick(category, index);
  }

  handleScrollPaint() {
    this.waitingForPaint = false;
    if (!this.scroll || !this.anchors) return;

    const top = this.scroll.scrollTop;
    const atEnd = top > 0 && top + this.scroll.clientHeight >= this.scroll.scrollHeight - 1;
    let active;
    for (const [i, category] of this.categories.entries()) {
      const group = this.categoryRefs[`category-${i}`];
      if (!group || group.container.style.display === 'none') continue;
      if (!this.hasStickyPosition) group.handleScroll(top);
      if (!active || group.top <= top + 1 || atEnd) active = category;
    }
    if (this.SEARCH_CATEGORY.emojis) active = this.SEARCH_CATEGORY;
    if (!active) return;
    const selected = isCustom(active) ? this.customAnchor.name : active.name;
    if (this.anchors.state.selected !== selected) this.anchors.setState({ selected });
  }
}
