import { renderToStaticMarkup } from 'react-dom/server';
import { cleanup, render } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { normalizeStatusTranslation } from '@/mastodon/actions/importer/normalizer';
import { computeHashtagBarForStatus } from '@/mastodon/components/hashtag_bar';

import { htmlStringToComponents } from '../html';

afterEach(() => vi.restoreAllMocks());
afterEach(cleanup);

describe('rich text styles', () => {
  it.each([
    ['style="color: &#114;ed;"', 'red'],
    ["StYlE = 'color: green;'", 'green'],
    ['STYLE\t= color:blue', 'blue'],
  ])(
    'renders %s without passing a style attribute to the HTML parser',
    (attribute, color) => {
      const parse = vi.spyOn(Element.prototype, 'innerHTML', 'set');
      const markup = renderToStaticMarkup(
        htmlStringToComponents(`<span ${attribute}>label</span>`),
      );

      expect(parse.mock.calls.flat().join(' ')).not.toMatch(/\sstyle\s*=/i);
      expect(markup).toBe(`<span style="color:${color}">label</span>`);
    },
  );

  it('keeps attribute-like text and quoted delimiters intact', () => {
    const markup = renderToStaticMarkup(
      htmlStringToComponents(
        '<p title="A > B, style=plain" data-note="style=label" style="font-weight: bold">style=example &amp; <b>text</b></p>',
      ),
    );
    const result = document.createElement('div');
    result.innerHTML = markup;
    const paragraph = result.querySelector('p')!;

    expect(paragraph.title).toBe('A > B, style=plain');
    expect(paragraph.style.fontWeight).toBe('bold');
    expect(paragraph.hasAttribute('data-note')).toBe(false);
    expect(paragraph.textContent).toBe('style=example & text');
    expect(paragraph.lastElementChild?.tagName).toBe('B');
  });

  it('passes an ordinary fragment to the HTML parser unchanged', () => {
    const source = '<p lang="en">A &amp; B<br>second line</p>';
    const parse = vi.spyOn(Element.prototype, 'innerHTML', 'set');
    const markup = renderToStaticMarkup(htmlStringToComponents(source));

    expect(parse).toHaveBeenCalledWith(source);
    expect(markup).toBe('<p lang="en">A &amp; B<br/>second line</p>');
  });

  it.each([
    ['data-wxw-style="color: blue"', '<span>label</span>'],
    ['data-wxw-style="color: blue" style="color: red"', '<span style="color:red">label</span>'],
    ['style="color: green" data-wxw-style="color: blue"', '<span style="color:green">label</span>'],
  ])('accepts only the original style attribute in %s', (attributes, expected) => {
    expect(renderToStaticMarkup(
      htmlStringToComponents(`<span ${attributes}>label</span>`),
    )).toBe(expected);
  });

  it('preserves styles around a removed quote fallback in a translation', () => {
    const parse = vi.spyOn(Element.prototype, 'innerHTML', 'set');
    const translation = normalizeStatusTranslation(
      {
        content: '<p style="color: red">first<br>second</p><p class="quote-inline">Quoted post</p>',
        spoiler_text: '',
      },
      new Map([['quote', true]]),
    );
    const markup = renderToStaticMarkup(
      htmlStringToComponents(translation.contentHtml),
    );

    expect(parse.mock.calls.flat().join(' ')).not.toMatch(/\sstyle\s*=/i);
    expect(markup).toBe('<p style="color:red">first<br/>second</p>');
  });

  it.each([
    ['original', 'blue'],
    ['translation', 'green'],
    ['unstyled', ''],
  ])('moves only the trailing hashtag into the bar (%s)', (mode, color) => {
    const inline = '<a href="/tags/Art" rel="tag">#Art</a>';
    const tail = '<p><a href="/tags/Cats" rel="tag">#<span>Cats</span></a></p>';
    const body = (label: string, css: string) =>
      `\n<p><b${css ? ` style="color: ${css}"` : ''}>${label}</b> ${inline}</p>${tail}\n`;
    const parse = vi.spyOn(Element.prototype, 'innerHTML', 'set');
    const { statusContent, hashtagsInBar } = computeHashtagBarForStatus({
      contentHtml: body('Original', mode === 'unstyled' ? '' : 'blue'),
      translation:
        mode === 'translation'
          ? normalizeStatusTranslation(
              { content: body('Translated', 'green'), spoiler_text: '' },
              new Map(),
            )
          : undefined,
      tags: [
        { name: 'Art', url: '/tags/Art' },
        { name: 'Cats', url: '/tags/Cats' },
      ],
      media_attachments: [],
    });
    const { container } = render(htmlStringToComponents(statusContent));

    expect(parse.mock.calls.flat().join(' ')).not.toMatch(/\sstyle\s*=/i);
    expect(hashtagsInBar).toEqual(['Cats']);
    expect(container.textContent).toBe(
      mode === 'translation' ? 'Translated #Art' : 'Original #Art',
    );
    expect(container.querySelector('b')?.style.color).toBe(color);
    expect(container.querySelector('a')?.getAttribute('href')).toBe('/tags/Art');
  });

  it.each([
    ['plain', '<pre>\n\nfirst\n  second</pre>'],
    ['word style in prose', '<p>Writing style</p><pre>\n\nfirst\n  second</pre>'],
    ['styled pre', '<pre style="color: blue">\n\nfirst\n  second</pre>'],
    ['styled ancestor', '<div style="color: green"><pre>\n\nfirst\n  second</pre></div>'],
  ])('retains one of two leading line feeds in pre (%s)', (_, source) => {
    const { container } = render(htmlStringToComponents(source));

    expect(container.querySelector('pre')?.textContent).toBe('\nfirst\n  second');
  });

  it('keeps a leading blank line when removing a quote and a trailing hashtag', () => {
    const translation = normalizeStatusTranslation(
      {
        content: '<pre>\n\nfirst</pre><p><a href="/tags/Cats" rel="tag">#Cats</a></p><p class="quote-inline">Quoted post</p>',
        spoiler_text: '',
      },
      new Map([['quote', true]]),
    );
    const { statusContent, hashtagsInBar } = computeHashtagBarForStatus({
      contentHtml: '',
      translation,
      tags: [{ name: 'Cats', url: '/tags/Cats' }],
      media_attachments: [],
    });
    const { container } = render(htmlStringToComponents(statusContent));

    expect(hashtagsInBar).toEqual(['Cats']);
    expect(container.textContent).toBe('\nfirst');
  });

  it.each(['div', 'h1', 'span'])(
    'preserves styles on %s when template CSS declarations are empty',
    (tag) => {
      const nativeStyle = Object.getOwnPropertyDescriptor(
        HTMLElement.prototype,
        'style',
      );
      const emptyStyle = document.createElement('span').style;
      vi.spyOn(HTMLElement.prototype, 'style', 'get').mockImplementation(
        function (this: HTMLElement) {
          return this.ownerDocument === document
            ? (nativeStyle?.get?.call(this) as CSSStyleDeclaration)
            : emptyStyle;
        },
      );

      const html = renderToStaticMarkup(
        htmlStringToComponents(
          `<${tag} style="background-color: red; color: yellow; font-size: 28px; font-weight: 700; line-height: 1.4; text-align: center; padding: 16px 12px; border-radius: 4px; position: fixed; opacity: 0; margin: 32px !important;" onclick="alert(1)">one<br>two</${tag}>`,
        ),
      );
      const result = document.createElement('div');
      result.innerHTML = html;
      const element = result.firstElementChild as HTMLElement;

      expect(element.tagName.toLowerCase()).toBe(tag);
      expect(element.style.backgroundColor).toBe('red');
      expect(element.style.color).toBe('yellow');
      expect(element.style.fontSize).toBe('28px');
      expect(element.style.fontWeight).toBe('700');
      expect(element.style.lineHeight).toBe('1.4');
      expect(element.style.textAlign).toBe('center');
      expect(element.style.paddingTop).toBe('16px');
      expect(element.style.paddingLeft).toBe('12px');
      expect(
        element.style.borderTopLeftRadius || element.style.borderRadius,
      ).toBe('4px');
      expect(element.style.position).toBe('');
      expect(element.style.opacity).toBe('');
      expect(element.style.margin).toBe('');
      expect(element.hasAttribute('onclick')).toBe(false);
      expect(element.innerHTML).toBe('one<br>two');
    },
  );
});
