import { IntlProvider } from 'react-intl';

import { act, cleanup, fireEvent, render } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { htmlFragmentToComponents, htmlStringToComponents } from 'mastodon/utils/html';

import { observeMfmLayout } from './wxw_mfm_layout';

const prefs = vi.hoisted(() => ({ wxw_mfm_animation: 'system' }));
vi.mock('mastodon/initial_state', async (original) => ({
  ...(await original<Record<string, unknown>>()),
  initialState: { meta: prefs },
}));
const systemMotion = Object.assign(new EventTarget(), { matches: false });
vi.stubGlobal('matchMedia', () => systemMotion);
vi.stubGlobal(
  'IntersectionObserver',
  class {
    observe = vi.fn();
    disconnect = vi.fn();
  },
);
vi.stubGlobal(
  'ResizeObserver',
  class {
    observe = vi.fn();
    disconnect = vi.fn();
  },
);

afterEach(() => {
  cleanup();
  prefs.wxw_mfm_animation = 'system';
  systemMotion.matches = false;
});

function mount(body: string) {
  const html = '<div class="wxw-mfm-root">' + body + '</div>';
  const nodes = htmlStringToComponents(html, {
    onText: (text) => <b key={text}>{text}</b>,
  });
  return render(<IntlProvider locale='en'>{nodes}</IntlProvider>);
}

describe('MFM display', () => {
  it('renders a server-parsed preview with the same blur controls and preserves its content', () => {
    const template = document.createElement('template');
    template.innerHTML = '<div class="wxw-mfm-root"><pre>\n\nline</pre><span class="wxw-mfm-blur"><a href="/@cat"><img src="/cat.png" alt=":cat:"></a></span><span data-wxw-style="color: red">Red</span></div>';
    const { container, getByText } = render(<IntlProvider locale='en'>{htmlFragmentToComponents(template.content)}</IntlProvider>);
    expect(container.querySelector('pre')?.textContent).toBe('\nline');
    expect(getByText('Red').style.color).toBe('red');
    const image = container.querySelector('img')!;
    const blur = image.closest('.wxw-mfm-blur')!;
    expect(blur.getAttribute('data-revealed')).toBe('false');
    fireEvent.click(image);
    expect(blur.getAttribute('data-revealed')).toBe('true');
  });

  it.each([200, 400, 600])(
    'disables the original emoji preview inside a %i%% zoom',
    (size) => {
      const { getByText } = mount(
        `<span style="font-size: ${size}%"><span class="wxw-mfm-spin">:large:</span></span><span class="wxw-mfm-spin">:normal:</span>`,
      );
      const selector =
        '[data-wxw-emoji-preview="mfm"] span[style^="font-size:"]';
      expect(
        getByText(':large:').closest<HTMLElement>(selector)?.style.fontSize,
      ).toBe(`${size}%`);
      expect(getByText(':normal:').closest(selector)).toBeNull();
    },
  );

  it('decorates sparkle text without reserving extra space around it', () => {
    const { container } = mount('<span class="wxw-mfm-sparkle">text</span>');
    const sparkle = container.querySelector('.wxw-mfm-root > .wxw-mfm-sparkle');
    expect(sparkle?.textContent).toBe('text');
    expect(sparkle?.querySelector('.wxw-mfm-stars[aria-hidden]')).toBeTruthy();
    act(() => {
      systemMotion.matches = true;
      systemMotion.dispatchEvent(new Event('change'));
    });
    expect(container.querySelector('.wxw-mfm-sparkle')).toBeNull();
    expect(container.textContent).toBe('text');
  });

  it('follows live system changes in automatic mode and respects an explicit choice', () => {
    for (const mode of ['system', 'on', 'off']) {
      prefs.wxw_mfm_animation = mode;
      const { container, unmount } = mount(
        '<span class="wxw-mfm-spin">text</span>',
      );
      for (const reduced of [true, false]) {
        act(() => {
          systemMotion.matches = reduced;
          systemMotion.dispatchEvent(new Event('change'));
        });
        expect(
          container
            .querySelector('.wxw-mfm-root')
            ?.getAttribute('data-wxw-mfm-animated'),
        ).toBe(String(mode === 'on' || (mode === 'system' && !reduced)));
      }
      unmount();
    }
  });

  it('reserves the visible rotation and the full spin cycle, including when motion is toggled', () => {
    const root = document.createElement('div');
    root.style.padding = '0px';
    vi.spyOn(root, 'clientWidth', 'get').mockReturnValue(400);
    const [rotate, spin] = ['rotate', 'spin'].map((name) => {
      const canvas = document.createElement('span');
      canvas.className = 'wxw-mfm-canvas';
      canvas.dataset.wxwMfmCanvas = name;
      const effect = document.createElement('span');
      effect.style.cssText = 'width:80px;height:20px;--wxw-mfm-deg:30deg';
      canvas.append(effect);
      root.append(canvas);
      return canvas;
    });
    const stop = observeMfmLayout(root, true);
    expect([rotate?.style.width, rotate?.style.height]).toEqual([
      '80px',
      '58px',
    ]);
    expect([spin?.style.width, spin?.style.height]).toEqual(['83px', '83px']);
    stop?.();
    const stopStatic = observeMfmLayout(root, false);
    expect(rotate?.hasAttribute('data-sized')).toBe(true);
    expect(spin?.hasAttribute('data-sized')).toBe(false);
    stopStatic?.();
  });

  it('scopes motion parameters to each element and checks typed inputs', () => {
    const { container } = mount(
      '<span class="wxw-mfm-spin" data-wxw-mfm-axis="y" data-wxw-mfm-speed="5s" data-wxw-mfm-direction="alternate"><span class="wxw-mfm-jump" data-wxw-mfm-speed="wrong">🍮</span></span>',
    );
    const spin = container.querySelector<HTMLElement>('.wxw-mfm-spin-y');
    expect(spin?.style.animationDirection).toBe('alternate');
    expect(spin?.style.getPropertyValue('--wxw-mfm-speed')).toBe('5s');
    expect(
      container
        .querySelector<HTMLElement>('.wxw-mfm-jump')
        ?.style.getPropertyValue('--wxw-mfm-speed'),
    ).toBe('');
  });

  it('shows an absolute timestamp and a relative age for older dates', () => {
    const { container } = mount(
      '<time class="wxw-mfm-unixtime" datetime="2000-01-01T00:00:00Z">UTC</time>',
    );
    expect(container.querySelector('time')?.dateTime).toBe(
      '2000-01-01T00:00:00Z',
    );
    expect(container.textContent).toMatch(/years ago/);
  });

  it('preserves code and plain text while the normal emoji handler receives prose', () => {
    const { container } = mount(
      ':cat:<code>:code:</code><span class="wxw-mfm-plain">:plain:<br>two</span>',
    );
    expect(container.querySelector('b')?.textContent).toBe(':cat:');
    expect(container.querySelector('code b, .wxw-mfm-plain b')).toBeNull();
    expect(container.querySelector('.wxw-mfm-plain br')).not.toBeNull();
  });

  it('reveals blurred text on the first click and activates its link on the next', () => {
    const { getByRole, getByText, queryByRole } = mount(
      '<span class="wxw-mfm-blur"><a href="#target">link</a></span>',
    );
    const text = getByText('link');
    expect(getByRole('button', { name: 'Show more' }).contains(text)).toBe(
      true,
    );
    expect(text.closest('a[href], [inert]')).toBeNull();
    expect(fireEvent.click(text)).toBe(false);
    expect(queryByRole('button')).toBeNull();
    const link = getByRole('link');
    expect(link.getAttribute('href')).toBe('#target');
    expect(fireEvent.click(link)).toBe(true);
  });

  it('reveals nested blur and search controls only after their enclosing blur opens', () => {
    const { container, getByRole, queryByRole } = mount(
      '<span class="wxw-mfm-blur">before <span class="wxw-mfm-blur">inner</span><span class="wxw-mfm-search" data-wxw-mfm-query="cat">cat search</span> after</span>',
    );
    const outer = getByRole('button');
    expect(outer).toBe(container.querySelector('.wxw-mfm-blur'));
    expect(queryByRole('searchbox')).toBeNull();
    fireEvent.keyDown(outer, { key: 'Enter' });
    expect(getByRole('searchbox')).toBeTruthy();
    const inner = getByRole('button', { name: 'Show more' });
    expect(inner).not.toBe(outer);
    fireEvent.keyDown(inner, { key: ' ' });
    expect(queryByRole('button', { name: 'Show more' })).toBeNull();
  });

  it('reveals a mixed paragraph from its image without opening the post or following its link', () => {
    const openPost = vi.fn();
    const followLink = vi.fn();
    const nodes = htmlStringToComponents(
      '<div class="wxw-mfm-root"><span class="wxw-mfm-blur">before <a href="#emoji">:cat:</a> after</span></div>',
      {
        onText: (text) =>
          text === ':cat:' ? <img key='cat' alt='cat' /> : text,
        onElement: (el, props, children) =>
          el.tagName === 'A' ? (
            <a key={String(props.key)} href='#emoji' onClick={followLink}>
              {children}
            </a>
          ) : undefined,
      },
    );
    const { getByRole, getByAltText } = render(
      <IntlProvider locale='en'>
        <div role='presentation' onMouseUp={openPost}>
          {nodes}
        </div>
      </IntlProvider>,
    );
    const img = getByAltText('cat');
    expect(getByRole('button').contains(img)).toBe(true);
    fireEvent.mouseUp(img);
    fireEvent.click(img);
    expect(openPost).not.toHaveBeenCalled();
    expect(followLink).not.toHaveBeenCalled();
    expect(getByRole('link').contains(getByAltText('cat'))).toBe(true);
    fireEvent.click(getByAltText('cat'));
    expect(followLink).toHaveBeenCalledTimes(1);
  });

  it('reveals blur by keyboard activation, keeps links, and edits a search before submission', () => {
    const { container, getByRole } = mount(
      '<span class="wxw-mfm-blur"><a href="https://example.org/">link</a></span><span class="wxw-mfm-search" data-wxw-mfm-query="cat" data-wxw-mfm-label="Search"></span>',
    );
    fireEvent.click(getByRole('button', { name: 'Show more' }));
    expect(
      container.querySelector('.wxw-mfm-blur')?.getAttribute('data-revealed'),
    ).toBe('true');
    expect(getByRole('link').getAttribute('href')).toBe('https://example.org/');
    const input = getByRole('searchbox') as HTMLInputElement;
    fireEvent.change(input, { target: { value: 'new query' } });
    expect(input.value).toBe('new query');
    const open = vi.spyOn(window, 'open').mockReturnValue(null);
    fireEvent.click(getByRole('button', { name: 'Search' }));
    expect(open).toHaveBeenCalledWith(
      'https://www.google.com/search?q=new+query',
      '_blank',
      'noopener,noreferrer',
    );
    open.mockRestore();
    expect(
      getByRole('button', { name: 'Search' }).querySelector(
        'svg[aria-hidden="true"]',
      ),
    ).not.toBeNull();
    expect(input.name).toBe('q');
  });
});
