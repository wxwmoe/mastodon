import ready from './mastodon/ready';

const itemSelector = '[data-wxw-sortable-item]';
const handleSelector = '[data-wxw-sortable-handle]';

const setupBatchMoves = (container: HTMLElement) => {
  const table = container.closest('.batch-table');
  const buttons =
    table?.querySelectorAll<HTMLButtonElement>('[data-wxw-move]');
  if (!table || !buttons?.length) return;

  const selected = 'input[type="checkbox"]:checked';
  const updateButtons = () => {
    const empty = !container.querySelector(selected);
    buttons.forEach((button) => {
      button.disabled = empty;
    });
  };
  updateButtons();
  table.addEventListener('change', () => queueMicrotask(updateButtons));

  buttons.forEach((button) => {
    button.addEventListener('click', () => {
      const rows = document.createDocumentFragment();
      container.querySelectorAll(selected).forEach((checkbox) => {
        const row = checkbox.closest(itemSelector);
        if (row?.parentElement === container) rows.append(row);
      });
      if (button.dataset.wxwMove === 'top') container.prepend(rows);
      else container.append(rows);
    });
  });
};

const setupSortable = (container: HTMLElement) => {
  setupBatchMoves(container);
  let active:
    | {
        item: HTMLElement;
        pointerId: number;
      }
    | undefined;

  const finish = (event: PointerEvent) => {
    if (active?.pointerId !== event.pointerId) return;

    active.item.classList.remove('wxw-sortable__item--dragging');
    if (container.hasPointerCapture(event.pointerId)) {
      container.releasePointerCapture(event.pointerId);
    }
    active = undefined;
  };

  container.addEventListener('pointerdown', (event) => {
    if (
      !event.isPrimary ||
      (event.pointerType === 'mouse' && event.button !== 0)
    )
      return;
    if (!(event.target instanceof Element)) return;

    const handle = event.target.closest<HTMLButtonElement>(handleSelector);
    const item = handle?.closest<HTMLElement>(itemSelector);
    if (!handle || item?.parentElement !== container) return;

    event.preventDefault();
    active = { item, pointerId: event.pointerId };
    item.classList.add('wxw-sortable__item--dragging');
    container.setPointerCapture(event.pointerId);
  });

  container.addEventListener('pointermove', (event) => {
    if (active?.pointerId !== event.pointerId) return;

    event.preventDefault();
    const target = document
      .elementFromPoint(event.clientX, event.clientY)
      ?.closest<HTMLElement>(itemSelector);
    if (!target || target === active.item || target.parentElement !== container)
      return;

    const bounds = target.getBoundingClientRect();
    if (event.clientY < bounds.top + bounds.height / 2) {
      target.before(active.item);
    } else {
      target.after(active.item);
    }

    const edge = 48;
    if (event.clientY < edge) window.scrollBy(0, -16);
    if (event.clientY > window.innerHeight - edge) window.scrollBy(0, 16);
  });

  container.addEventListener('pointerup', finish);
  container.addEventListener('pointercancel', finish);
  container.addEventListener('lostpointercapture', finish);

  container
    .querySelectorAll<HTMLButtonElement>(handleSelector)
    .forEach((handle) => {
      handle.addEventListener('keydown', (event) => {
        if (!['ArrowUp', 'ArrowDown', 'Home', 'End'].includes(event.key))
          return;

        const item = handle.closest<HTMLElement>(itemSelector);
        if (item?.parentElement !== container) return;

        event.preventDefault();
        const items = Array.from(
          container.querySelectorAll<HTMLElement>(itemSelector),
        );
        const index = items.indexOf(item);
        if (event.key === 'ArrowUp' && index > 0)
          items[index - 1]?.before(item);
        if (event.key === 'ArrowDown' && index < items.length - 1)
          items[index + 1]?.after(item);
        if (event.key === 'Home') container.prepend(item);
        if (event.key === 'End') container.append(item);
        handle.focus();
      });
    });
};

void ready(() => {
  document
    .querySelectorAll<HTMLElement>('[data-wxw-sortable]')
    .forEach(setupSortable);

  const orderForm = document.querySelector<HTMLFormElement>('form[data-wxw-order-field]');
  const orderField = orderForm?.dataset.wxwOrderField;
  if (orderForm && orderField) {
    orderForm.addEventListener('formdata', (event) => {
      const items = document.querySelectorAll<HTMLElement>(itemSelector);
      event.formData.set(
        orderField,
        JSON.stringify(
          Array.from(items, (item) => item.dataset.wxwSortableItem),
        ),
      );
    });
  }
});
