import {
  createContext,
  createElement,
  useCallback,
  useContext,
  useEffect,
  useLayoutEffect,
  useReducer,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import type {
  ChangeEvent,
  KeyboardEvent,
  MouseEvent,
  ReactNode,
  SubmitEvent,
} from 'react';

import { FormattedRelativeTime, useIntl } from 'react-intl';

import ClockIcon from '@/images/icons/icon_clock.svg?react';
import SearchIcon from '@/material-icons/400-24px/search.svg?react';
import { initialState } from 'mastodon/initial_state';
import { relativeTimeParts } from 'mastodon/utils/time';

import { Icon } from './icon';
import { observeMfmEmojiPreview } from './wxw_mfm_emoji_preview';
import { observeMfmLayout } from './wxw_mfm_layout';

const Motion = createContext(true);
let reducedMotion: MediaQueryList | undefined;
const systemMotion = () =>
  (reducedMotion ??= window.matchMedia('(prefers-reduced-motion: reduce)'));
const motionMode = () => initialState?.meta.wxw_mfm_animation;
function playback() {
  switch (motionMode()) {
    case 'on':
      return true;
    case 'off':
      return false;
    default:
      return !systemMotion().matches;
  }
}
function subscribeMotion(change: () => void) {
  if (motionMode() === 'on' || motionMode() === 'off') return () => undefined;
  const query = systemMotion();
  query.addEventListener('change', change);
  return () => {
    query.removeEventListener('change', change);
  };
}

const MfmRoot = ({ children }: { children: ReactNode }) => {
  const root = useRef<HTMLDivElement>(null);
  const animated = useSyncExternalStore(subscribeMotion, playback);
  useLayoutEffect(() => {
    if (!root.current) return;
    const stopLayout = observeMfmLayout(root.current, animated);
    const stopPreview =
      animated && observeMfmEmojiPreview(root.current, observeSparkles);
    return () => {
      if (stopPreview) stopPreview();
      stopLayout?.();
    };
  }, [animated, children]);
  return (
    <Motion.Provider value={animated}>
      <div
        className='wxw-mfm-root'
        data-wxw-mfm-animated={animated}
        data-wxw-emoji-preview='mfm'
        ref={root}
      >
        {children}
      </div>
    </Motion.Provider>
  );
};

const prefix = 'wxw-mfm-';
const motions = new Set([
  'jelly',
  'tada',
  'spin',
  'bounce',
  'jump',
  'shake',
  'twitch',
  'rainbow',
]);
const axes = ['x', 'y', 'both'];
const borders = [
  'solid',
  'hidden',
  'dotted',
  'dashed',
  'double',
  'groove',
  'ridge',
  'inset',
  'outset',
];
const fonts = ['serif', 'monospace', 'cursive', 'fantasy', 'math', 'emoji'];
const timePattern = /^-?(?:\d{1,5}(?:\.\d{1,4})?|\.\d{1,4})(?:ms|s)$/;
const numberPattern = /^-?\d{1,6}(?:\.\d{1,8})?$/;

function observeSparkles(el: HTMLElement) {
  let visible = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  function draw() {
    if (!visible || document.hidden) return;
    if (el.childElementCount < 5) {
      const star = document.createElement('i');
      star.className = 'wxw-mfm-star';
      const roll = Math.random();
      const size = Math.random();
      const x = Math.random() * 100;
      const y = Math.random() * 100;
      star.style.color =
        roll < 0.6 ? '#ffe202' : roll < 0.8 ? '#ff1493' : '#00ffff';
      star.style.setProperty('--wxw-mfm-star-size', `${12.8 + size * 19.2}px`);
      star.style.animationDuration = `${1 + size}s`;
      star.style.left = `${x}%`;
      star.style.top = `${y}%`;
      // At either edge the whole star stays inside the decoration layer.
      star.style.translate = `${-x}% ${-y}%`;
      star.addEventListener(
        'animationend',
        () => {
          star.remove();
        },
        {
          once: true,
        },
      );
      el.append(star);
    }
    timer = setTimeout(draw, 500 + Math.random() * 500);
  }
  function refresh() {
    clearTimeout(timer);
    el.replaceChildren();
    draw();
  }
  const observer = new IntersectionObserver(([entry]) => {
    visible = entry?.isIntersecting ?? false;
    refresh();
  });
  observer.observe(el);
  document.addEventListener('visibilitychange', refresh);
  return () => {
    clearTimeout(timer);
    observer.disconnect();
    document.removeEventListener('visibilitychange', refresh);
    el.replaceChildren();
  };
}

const Sparkle = ({ children }: { children: ReactNode }) => {
  const host = useRef<HTMLSpanElement>(null);
  const animated = useContext(Motion);
  useEffect(() => {
    const el = host.current;
    return el && animated ? observeSparkles(el) : undefined;
  }, [animated]);
  if (!animated) return children;
  return (
    <span className='wxw-mfm-sparkle'>
      {children}
      <span className='wxw-mfm-stars' aria-hidden ref={host} />
    </span>
  );
};

const BlurConcealed = createContext(false);
const BlurLabelRevealed = createContext<(() => void) | undefined>(undefined);
const concealedBlur = '.wxw-mfm-blur[data-revealed="false"]';

function hasVisibleLabel(node: Node): boolean {
  if (node instanceof Text) return node.data.trim().length > 0;
  if (!(node instanceof Element) || node.matches(concealedBlur)) return false;
  return (
    node.matches('img, svg, [role="img"], .emoji-loading') ||
    Array.from(node.childNodes).some(hasVisibleLabel)
  );
}

const BlurLink = ({ children }: { children: ReactNode }) => {
  const concealed = useContext(BlurConcealed);
  const [revealedParts, onReveal] = useReducer((n: number) => n + 1, 0);
  const host = useRef<HTMLSpanElement>(null);
  useLayoutEffect(() => {
    const link = host.current?.querySelector('a[href]');
    if (
      !link ||
      (!concealed &&
        (!link.querySelector(concealedBlur) || hasVisibleLabel(link)))
    )
      return;

    // Keep the loaded contents in place while the disclosure owns the link.
    const attributes = [
      'href',
      'title',
      'data-menu-hashtag',
      'data-hover-card-account',
    ]
      .map((name) => link.getAttributeNode(name))
      .filter((attribute) => attribute !== null);
    for (const attribute of attributes) link.removeAttributeNode(attribute);
    // React Router still handles clicks on the whitespace between disclosures.
    const stopActivation = (event: Event) => {
      event.preventDefault();
      event.stopPropagation();
    };
    link.addEventListener('click', stopActivation);
    link.addEventListener('mouseup', stopActivation);
    return () => {
      link.removeEventListener('click', stopActivation);
      link.removeEventListener('mouseup', stopActivation);
      for (const attribute of attributes) link.setAttributeNode(attribute);
    };
  }, [concealed, children, revealedParts]);
  return (
    <BlurLabelRevealed.Provider value={onReveal}>
      <span ref={host}>{children}</span>
    </BlurLabelRevealed.Provider>
  );
};

const BlurControl = ({
  control,
  children,
}: {
  control: ReactNode;
  children: ReactNode;
}) => (useContext(BlurConcealed) ? children : control);

// Keep the visible contents of a concealed control in the browser's hit test.
export function mfmBlurControl(
  el: HTMLElement,
  props: Record<string, unknown>,
  children: ReactNode[],
  control: ReactNode,
) {
  const link = el.localName === 'a';
  if (
    control === null ||
    (!link &&
      el.className !== 'wxw-mfm-search' &&
      el.className !== 'wxw-mfm-blur') ||
    (!el.parentElement?.closest('div.wxw-mfm-root .wxw-mfm-blur') &&
      !(
        link &&
        el.closest('div.wxw-mfm-root') &&
        el.querySelector('.wxw-mfm-blur')
      ))
  ) {
    return control;
  }

  if (link) return <BlurLink key={String(props.key)}>{control}</BlurLink>;
  return (
    <BlurControl key={String(props.key)} control={control}>
      {children}
    </BlurControl>
  );
}

const stopClick = (e: MouseEvent) => {
  e.stopPropagation();
};

const Blur = ({ children }: { children: ReactNode }) => {
  const intl = useIntl();
  const [revealed, setRevealed] = useState(false);
  const onLabelReveal = useContext(BlurLabelRevealed);
  const focusAfterReveal = useRef<HTMLSpanElement>(null);
  useLayoutEffect(() => {
    const control = focusAfterReveal.current;
    if (!revealed || !control) return;
    focusAfterReveal.current = null;
    const link = control.closest('a');
    if (!link) return;
    const next = hasVisibleLabel(link)
      ? link
      : control.querySelector<HTMLElement>(concealedBlur);
    next?.focus({ preventScroll: true });
  }, [revealed]);
  const reveal = useCallback(
    (e: MouseEvent | KeyboardEvent) => {
      if ('key' in e && e.key !== 'Enter' && e.key !== ' ') return;
      e.preventDefault();
      e.stopPropagation();
      if ('key' in e && e.currentTarget instanceof HTMLSpanElement)
        focusAfterReveal.current = e.currentTarget;
      setRevealed(true);
      onLabelReveal?.();
    },
    [onLabelReveal],
  );
  const label = intl.formatMessage({
    id: 'status.show_more',
    defaultMessage: 'Show more',
  });
  return (
    <span
      className='wxw-mfm-blur'
      data-revealed={revealed}
      role={revealed ? undefined : 'button'}
      tabIndex={revealed ? undefined : 0}
      aria-label={revealed ? undefined : label}
      onMouseUp={revealed ? undefined : stopClick}
      onClickCapture={revealed ? undefined : reveal}
      onKeyDown={revealed ? undefined : reveal}
    >
      <span className='wxw-mfm-blurred' aria-hidden={!revealed}>
        <BlurConcealed.Provider value={!revealed}>
          {children}
        </BlurConcealed.Provider>
      </span>
    </span>
  );
};

const Search = ({ query }: { query: string }) => {
  const intl = useIntl();
  const label = intl.formatMessage({
    id: 'navigation_bar.search',
    defaultMessage: 'Search',
  });
  const [value, setValue] = useState(query);
  const change = useCallback((e: ChangeEvent<HTMLInputElement>) => {
    setValue(e.target.value);
  }, []);
  const search = useCallback(
    (e: SubmitEvent<HTMLFormElement>) => {
      e.preventDefault();
      const url = new URL('https://www.google.com/search');
      url.searchParams.set('q', value);
      window.open(url.href, '_blank', 'noopener,noreferrer');
    },
    [value],
  );
  return (
    <form className='wxw-mfm-search' onSubmit={search}>
      <input
        type='search'
        name='q'
        value={value}
        aria-label={label}
        onChange={change}
        onClick={stopClick}
      />
      <button type='submit' onClick={stopClick}>
        <Icon id='search' icon={SearchIcon} />
        {label}
      </button>
    </form>
  );
};

const Timestamp = ({ iso }: { iso: string }) => {
  const intl = useIntl();
  const date = new Date(iso);
  const relative = relativeTimeParts(date.getTime());
  const years = relative.unit === 'day' && Math.abs(relative.value) >= 365;
  const absolute = intl.formatDate(date, {
    dateStyle: 'medium',
    timeStyle: 'medium',
  });
  return (
    <span className='wxw-mfm-unixtime'>
      <Icon id='clock' icon={ClockIcon} />
      <time dateTime={iso} title={absolute}>
        {absolute}
      </time>{' '}
      (
      <FormattedRelativeTime
        unit={years ? 'year' : relative.unit}
        value={years ? Math.trunc(relative.value / 365) : relative.value}
        numeric='auto'
        updateIntervalInSeconds={relative.unit === 'day' ? undefined : 1}
      />
      )
    </span>
  );
};

export function mfmElement(
  el: HTMLElement,
  props: Record<string, unknown>,
  children: ReactNode[],
) {
  if (!el.closest('div.wxw-mfm-root')) return undefined;
  const name = el.className.startsWith(prefix)
    ? el.className.slice(prefix.length)
    : '';
  const key = String(props.key);
  const value = (arg: string) => el.getAttribute('data-wxw-mfm-' + arg) ?? '';
  if (el.localName === 'div' && name === 'root')
    return <MfmRoot key={key}>{children}</MfmRoot>;
  if (el.localName === 'time' && name === 'unixtime') {
    const iso = el.getAttribute('datetime') ?? '';
    if (Number.isFinite(Date.parse(iso)))
      return <Timestamp key={key} iso={iso} />;
  }
  if (el.localName !== 'span') return undefined;
  const canvas = (effect: ReactNode) => (
    <span key={key} className='wxw-mfm-canvas' data-wxw-mfm-canvas={name}>
      {effect}
    </span>
  );
  if (name === 'sparkle') return <Sparkle key={key}>{children}</Sparkle>;
  if (name === 'blur') return <Blur key={key}>{children}</Blur>;
  if (name === 'search') return <Search key={key} query={value('query')} />;
  const style: Record<string, string> = {
    ...(props.style as Record<string, string> | undefined),
  };
  let className = el.className;
  if (motions.has(name)) {
    for (const arg of ['speed', 'delay']) {
      const time = value(arg);
      if (timePattern.test(time) && (arg === 'delay' || parseFloat(time) >= 0))
        style['--wxw-mfm-' + arg] = time;
    }
    if (name === 'spin') {
      if (['x', 'y'].includes(value('axis')))
        className += ' wxw-mfm-spin-' + value('axis');
      if (['reverse', 'alternate'].includes(value('direction')))
        style.animationDirection = value('direction');
    }
  } else if (name === 'position' || name === 'scale' || name === 'rotate') {
    for (const arg of name === 'rotate' ? ['deg'] : ['x', 'y']) {
      if (numberPattern.test(value(arg)))
        style['--wxw-mfm-' + arg] =
          value(arg) +
          (name === 'rotate' ? 'deg' : name === 'position' ? 'em' : '');
    }
  } else if (name === 'flip' && axes.includes(value('axis'))) {
    className += ' wxw-mfm-flip-' + value('axis');
  } else if (name === 'border') {
    if (borders.includes(value('border'))) style.borderStyle = value('border');
    if (value('clip') === 'off') className += ' wxw-mfm-noclip';
  } else if (name === 'font' && fonts.includes(value('font'))) {
    style.fontFamily = value('font');
  } else {
    return undefined;
  }
  if (
    (motions.has(name) && name !== 'rainbow') ||
    ['position', 'rotate', 'scale'].includes(name)
  )
    return canvas(
      <span className={className} style={style}>
        {children}
      </span>,
    );
  return createElement('span', { key, className, style }, children);
}
