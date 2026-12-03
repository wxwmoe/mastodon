import { createRoot } from 'react-dom/client';

import { IntlProvider } from 'mastodon/locales';
import { htmlFragmentToComponents } from 'mastodon/utils/html';

export function renderMfmPreviews(previews: NodeListOf<HTMLElement>) {
  for (const preview of previews) {
    const range = document.createRange();
    range.selectNodeContents(preview);
    const children = htmlFragmentToComponents(range.extractContents(), {
      onAttribute(name, value, tag) {
        if (tag === 'img' && ['data-original', 'data-static', 'draggable', 'width', 'height'].includes(name)) {
          return [name, value];
        }
        return undefined;
      },
    });
    createRoot(preview).render(<IntlProvider>{children}</IntlProvider>);
  }
}
