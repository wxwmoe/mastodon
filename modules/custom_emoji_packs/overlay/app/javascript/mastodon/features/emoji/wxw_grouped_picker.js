import { Children, cloneElement, createElement } from 'react';

import Picker from 'emoji-mart/dist-es/components/picker/nimble-picker';

import { initialState } from '@/mastodon/initial_state';

import PickerCategory, { PickerCellMetrics } from './wxw_picker_category';
import { createPickerImageLoader } from './wxw_picker_images';

const isCustom = ({ id }) => id === 'custom' || id.startsWith('custom-');

export default class GroupedPicker extends Picker {
  constructor(props) {
    super(props);
    this.images = createPickerImageLoader(this);
    const size = props.emojiSize + 12;
    const grid = { columns: props.perLine, width: size, height: size };
    this.state = { ...this.state, firstRender: false, nativeGrid: grid, customGrid: grid };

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
    this.testStickyPosition();
    this.resize = new ResizeObserver(this.measure);
    for (const element of [this.scroll, ...this.metrics.children]) this.resize.observe(element);
    this.measure();
    this.refreshLayout();
    this.images.start();
  }

  componentWillUnmount() {
    this.resize.disconnect();
    this.images.stop();
    super.componentWillUnmount();
  }

  setMetrics = element => { this.metrics = element; };

  measure = () => {
    const style = getComputedStyle(this.scroll);
    const available = this.scroll.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
    if (!available) return;
    const changes = {};
    for (const [index, key] of ['nativeGrid', 'customGrid'].entries()) {
      const { offsetWidth: width, offsetHeight: height } = this.metrics.children[index];
      if (!width || !height) continue;
      const columns = Math.max(1, Math.floor(available / width));
      const old = this.state[key];
      if (old.width !== width || old.height !== height || old.columns !== columns) changes[key] = { columns, width, height };
    }
    if (Object.keys(changes).length) this.setState(changes);
    else this.refreshLayout();
  };

  refreshLayout = () => {
    this.updateCategoriesSize();
    this.handleScrollPaint();
  };

  handleAnchorClick(category, index) {
    const group = this.categoryRefs[`category-${index}`];
    const jump = () => {
      group?.memoizeSize();
      super.handleAnchorClick(category, index);
    };
    if (group?.props.grid && !group.state.expanded) group.setExpanded(true, jump);
    else jump();
  }

  handleScrollPaint() {
    this.waitingForPaint = false;
    if (!this.scroll || !this.anchors) return;

    const view = this.scroll.getBoundingClientRect();
    const top = this.scroll.scrollTop;
    const atEnd = top > 0 && top + this.scroll.clientHeight >= this.scroll.scrollHeight - 1;
    let active;
    for (const [i, category] of this.categories.entries()) {
      const group = this.categoryRefs[`category-${i}`];
      if (!group || group.container.style.display === 'none') continue;
      group.updateWindow(view);
      if (!this.hasStickyPosition) group.handleScroll(top);
      if (!active || group.top <= top + 1 || atEnd) active = category;
    }
    if (this.SEARCH_CATEGORY.emojis) active = this.SEARCH_CATEGORY;
    if (!active) return;
    const selected = isCustom(active) ? this.customAnchor.name : active.name;
    if (this.anchors.state.selected !== selected) this.anchors.setState({ selected });
  }

  render() {
    // Emoji Mart owns search, keyboard shortcuts, anchors and the full catalog.
    // Replace its eager category renderer before React mounts any emoji.
    const picker = super.render();
    const children = Children.map(picker.props.children, child => {
      if (child?.props.className !== 'emoji-mart-scroll') return child;
      return cloneElement(child, {}, Children.map(child.props.children, category => {
        const { id } = category.props;
        const regular = id !== 'search' && id !== 'recent';
        const grid = isCustom(category.props) ? this.state.customGrid : this.state.nativeGrid;
        return createElement(PickerCategory, {
          ...category.props,
          grid: regular ? grid : undefined,
          images: this.images,
          onLayout: this.refreshLayout,
          initiallyExpanded: this.mode === 'expanded' || (this.mode === 'auto' && (!this.favorites.size || this.favorites.has(id))),
        });
      }));
    });
    // Both cell sizes follow the active theme and optional custom-emoji zoom.
    const metrics = createElement(PickerCellMetrics, { elementRef: this.setMetrics, size: this.props.emojiSize });
    return cloneElement(picker, {}, children, metrics);
  }
}
