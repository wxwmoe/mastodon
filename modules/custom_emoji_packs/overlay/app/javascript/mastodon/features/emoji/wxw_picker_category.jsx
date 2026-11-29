import Category from 'emoji-mart/dist-es/components/category';
import NimbleEmoji from 'emoji-mart/dist-es/components/emoji/nimble-emoji';

export function PickerCellMetrics({ elementRef, size }) {
  const style = { width: size, height: size, display: 'inline-block' };
  return (
    <div className='wxw-picker-metrics emoji-mart-category' ref={elementRef} inert aria-hidden>
      <button type='button' className='emoji-mart-emoji emoji-mart-emoji-native'><span style={style} /></button>
      <button type='button' className='emoji-mart-emoji emoji-mart-emoji-custom'><img alt='' style={style} /></button>
    </div>
  );
}

// Search and frequently used already return short lists. The catalog groups keep
// their full scroll height while only mounting the rows around the viewport.
export default class PickerCategory extends Category {
  state = { expanded: this.props.initiallyExpanded, start: 0, end: 0 };
  watched = new Map();
  setList = list => { this.list = list; };
  onFocus = event => { this.focused = Number(event.target.closest('li')?.dataset.index); };
  onBlur = () => { this.focused = undefined; };

  getEmojis() {
    return this.props.grid ? this.props.emojis : super.getEmojis();
  }

  shouldComponentUpdate(props, state) {
    return this.state !== state || this.props.grid !== props.grid || super.shouldComponentUpdate(props, state);
  }

  addLazyloadObserver() {
    const images = new Set(this.container.querySelectorAll('img[data-src]'));
    for (const [image, release] of this.watched) {
      if (images.has(image)) continue;
      release();
      this.watched.delete(image);
    }
    for (const image of images) {
      if (!this.watched.has(image)) this.watched.set(image, this.props.images.watch(image));
    }
  }

  removeLazyloadObserver() {
    for (const release of this.watched.values()) release();
    this.watched.clear();
  }

  setExpanded(expanded, after) {
    if (!expanded) this.focused = undefined;
    this.setState({ expanded, start: 0, end: 0 }, () => {
      this.props.onLayout();
      after?.();
    });
  }

  toggle = () => this.setExpanded(!this.state.expanded);

  updateDisplay(display) {
    super.updateDisplay(display);
    if (display === 'none' && this.props.grid && (this.state.start || this.state.end)) {
      this.focused = undefined;
      this.setState({ start: 0, end: 0 });
    }
  }

  updateWindow(view) {
    if (!this.list) return;
    const { columns, height } = this.props.grid;
    const box = this.list.getBoundingClientRect();
    const length = this.props.emojis.length;
    const nearTop = view.top - view.height;
    const nearBottom = view.bottom + view.height;
    let start = 0;
    let end = 0;
    if (box.bottom > nearTop && box.top < nearBottom) {
      start = Math.max(0, Math.floor((nearTop - box.top) / height) * columns);
      end = Math.min(length, Math.ceil((nearBottom - box.top) / height) * columns);
    }
    if (start !== this.state.start || end !== this.state.end) this.setState({ start, end });
  }

  render() {
    const { grid, id, name, i18n, emojis, emojiProps, hasStickyPosition } = this.props;
    if (!grid) return super.render();
    const { expanded, start, end } = this.state;
    const label = i18n.categories[id] || name;
    const items = [];
    const item = index => (
      <li key={index} data-index={index} aria-posinset={index + 1} aria-setsize={emojis.length}
        style={{ insetInlineStart: (index % grid.columns) * grid.width, top: Math.floor(index / grid.columns) * grid.height }}>
        {NimbleEmoji({ emoji: emojis[index], data: this.data, ...emojiProps, lazy: true })}
      </li>
    );
    if (expanded) {
      // Retain keyboard focus when a wheel scroll moves its row out of view.
      const focused = this.focused;
      if (focused < start) items.push(item(focused));
      for (let i = start; i < Math.min(end, emojis.length); i++) items.push(item(i));
      if (focused >= end && focused < emojis.length) items.push(item(focused));
    }
    return (
      <section ref={this.setContainerRef} className='emoji-mart-category wxw-picker-category' aria-label={label}>
        <div className='emoji-mart-category-label' data-name={name} style={hasStickyPosition ? undefined : { height: 28 }}>
          <span ref={this.setLabelRef} aria-hidden style={hasStickyPosition ? undefined : { position: 'absolute' }}>{label}</span>
          <button type='button' className='wxw-emoji-category-toggle' aria-label={label} aria-expanded={expanded} onClick={this.toggle} />
        </div>
        {expanded && <ul ref={this.setList} onFocus={this.onFocus} onBlur={this.onBlur} className='emoji-mart-category-list wxw-picker-grid'
          style={{ height: Math.ceil(emojis.length / grid.columns) * grid.height }}>{items}</ul>}
      </section>
    );
  }
}
