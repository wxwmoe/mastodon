import { defaultTreeAdapter, parseFragment, serialize } from 'parse5';

import { inertStyleAttribute } from './wxw_rich_text_styles';

export { inertStyleAttribute, richTextStyle } from './wxw_rich_text_styles';

const templateAdapter: typeof defaultTreeAdapter = {
  ...defaultTreeAdapter,
  getAttrList(element) {
    return element.attrs
      .filter((attr) => attr.name !== inertStyleAttribute)
      .map((attr) =>
        attr.name === 'style' ? { ...attr, name: inertStyleAttribute } : attr,
      );
  },
  getTextNodeContent(node) {
    const parent = node.parentNode;
    // HTML parsing consumes one initial LF in these elements, including on reparse.
    if (node.value.startsWith('\n') && parent && defaultTreeAdapter.isElementNode(parent) &&
        parent.namespaceURI === 'http://www.w3.org/1999/xhtml' &&
        /^(pre|textarea|listing)$/.test(parent.tagName) && parent.childNodes[0] === node) {
      return '\n' + node.value;
    }
    return node.value;
  },
};

export function richTextTemplate(html: string) {
  const template = document.createElement('template');
  // Even parsing a style attribute in a detached template triggers CSP.
  template.innerHTML = /\bstyle\b/i.test(html)
    ? serialize(parseFragment(html), { treeAdapter: templateAdapter })
    : html;
  return template;
}

export function stripQuoteFallback(html: string) {
  const fragment = parseFragment(html, { sourceCodeLocationInfo: true });
  const pending = fragment.childNodes.slice().reverse();
  while (pending.length) {
    const node = pending.pop()!;
    if (!defaultTreeAdapter.isElementNode(node)) continue;

    if (node.attrs.some((attr) =>
      attr.name === 'class' && attr.value.split(/[\t\n\f\r ]+/).includes('quote-inline'),
    )) {
      return withoutSourceRange(html, node.sourceCodeLocation);
    }
    for (let i = node.childNodes.length - 1; i >= 0; i--) {
      pending.push(node.childNodes[i]!);
    }
  }
  return html;
}

function withoutSourceRange(html: string, range?: { startOffset: number; endOffset: number } | null) {
  return range ? html.slice(0, range.startOffset) + html.slice(range.endOffset) : html;
}

export function stripLastHtmlNode(html: string) {
  const fragment = parseFragment(html, { sourceCodeLocationInfo: true });
  return withoutSourceRange(html, fragment.childNodes.at(-1)?.sourceCodeLocation);
}

// NB: This function can still return unsafe HTML
export const unescapeHTML = (html: string) => {
  const wrapper = document.createElement('template');
  wrapper.innerHTML = html
    .replace(/<br(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>/gi, '\n')
    .replace(/<\/p><p>/g, '\n\n')
    .replace(
      /<(\/?)(p|h[1-6]|ul|ol|li|blockquote|pre|div|hr|details|summary|dl|dt|dd|header|footer|hgroup)(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>|<(?:[^>"']|"[^"]*"|'[^']*')*>/gi,
      (_, closing: string | undefined, tag: string | undefined) => {
        const name = tag?.toLowerCase();
        // A pre element would consume its leading newline during HTML parsing.
        return name ? `<${closing}${name === 'pre' ? 'div' : name}>` : '';
      },
    );

  // Only block tags survive stripping; decoded literal tags stay text.
  const boundaries = new WeakSet<Node>();
  for (const element of wrapper.content.querySelectorAll('*')) {
    const before = document.createTextNode('');
    const after = document.createTextNode('');
    boundaries.add(before).add(after);
    element.before(before);
    element.after(after);
  }

  const walker = document.createTreeWalker(
    wrapper.content,
    NodeFilter.SHOW_TEXT,
  );
  let text = '';
  let pendingBoundary = false;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (boundaries.has(node)) {
      pendingBoundary = text.length > 0;
      continue;
    }
    const content = node.textContent ?? '';
    if (
      pendingBoundary &&
      content &&
      !text.endsWith('\n') &&
      !content.startsWith('\n')
    ) {
      text += '\n';
    }
    text += content;
    if (content) pendingBoundary = false;
  }
  return text;
};
