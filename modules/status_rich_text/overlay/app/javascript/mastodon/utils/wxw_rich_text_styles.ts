import htmlConfig from '../../config/html-tags.json';

export const inertStyleAttribute = 'data-wxw-style';

const allowedStyles = new Set(
  htmlConfig.styles.flatMap((property) => {
    // Browsers may expose allowed border shorthands as individual CSSOM properties.
    if (/^border-(color|style|width)$/.test(property)) {
      return [
        property,
        ...['top', 'right', 'bottom', 'left'].map((side) =>
          property.replace('border-', `border-${side}-`),
        ),
      ];
    }
    if (property === 'border-radius') {
      return [
        property,
        ...['top-left', 'top-right', 'bottom-right', 'bottom-left'].map(
          (corner) => `border-${corner}-radius`,
        ),
      ];
    }
    return property;
  }),
);

export function richTextStyle(cssText: string) {
  // Template contents may expose an empty CSS declaration in browsers.
  const style = document.createElement('span').style;
  style.cssText = cssText;

  return Object.fromEntries(
    Array.from(style)
      .filter(
        (property) =>
          allowedStyles.has(property) &&
          !style.getPropertyPriority(property),
      )
      .map((property) => [
        property.replace(/-([a-z])/g, (_, letter: string) =>
          letter.toUpperCase(),
        ),
        style.getPropertyValue(property),
      ]),
  );
}

export function restorePrerenderedStyles(root: ParentNode) {
  const selector = `:is(.status__content, .admin-account-bio__content, .account-card__bio, .admin-account-bio__fields dd, .poll__option__text) [${inertStyleAttribute}]`;
  for (const element of root.querySelectorAll<HTMLElement>(selector)) {
    Object.assign(element.style, richTextStyle(element.getAttribute(inertStyleAttribute)!));
    element.removeAttribute(inertStyleAttribute);
  }
}
