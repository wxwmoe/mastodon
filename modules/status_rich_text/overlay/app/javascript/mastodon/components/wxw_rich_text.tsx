import type { ComponentProps, MouseEventHandler } from 'react';

import { useIntl } from 'react-intl';

import { openModal } from '@/mastodon/actions/modal';
import { isUnicodeEmoji } from '@/mastodon/features/emoji/utils';
import { useAppDispatch } from '@/mastodon/store';

import { EmojiHTML } from './emoji/html';

function parseUrl(value: string, base?: string) {
  try {
    return new URL(value, base);
  } catch {
    return null;
  }
}

function matchesUrl(label: string, target: URL) {
  if (!label || /[\s\\]/u.test(label)) return false;
  if (label.startsWith('//')) return parseUrl(label, target.href)?.href === target.href;
  if (/^[/?#]/.test(label)) return false;
  const address = /^https?:\/\//i.test(label) ? label : `${target.protocol}//${label}`;
  return parseUrl(address)?.href === target.href;
}

const hidden = '.invisible, [hidden], [aria-hidden="true"]';

function linkText(node: Node): string {
  if (!(node instanceof Element)) return node.nodeType === Node.TEXT_NODE ? node.textContent ?? '' : '';
  if (node instanceof HTMLImageElement || node.matches('span.emoji-loading')) {
    const code = node instanceof HTMLImageElement ? node.alt : node.getAttribute('title');
    return node.classList.contains('emojione') && code && isUnicodeEmoji(code) ? code : '\uFFFC';
  }
  return Array.from(node.childNodes, linkText).join('');
}

function showsDestination(link: HTMLAnchorElement, target: URL) {
  const hasEmoji = link.querySelector('img, span.emoji-loading') !== null;
  const label = (hasEmoji ? linkText(link) : link.textContent).trim();
  if (!link.querySelector(hidden)) return matchesUrl(label, target);

  // Mastodon hides the scheme and the tail of long URLs inside spans.
  const copy = link.cloneNode(true) as HTMLAnchorElement;
  copy.querySelectorAll(hidden).forEach((part) => part.remove());
  const visible = (hasEmoji ? linkText(copy) : copy.textContent).trim();
  if (matchesUrl(visible, target)) return true;
  if (!matchesUrl(label, target)) return false;
  const bare = label.replace(/^https?:\/\/(?:www\.)?/i, '');
  if (visible === bare) return true;
  const characters = Array.from(bare);
  return (
    copy.querySelector('span.ellipsis') !== null &&
    characters.length > 31 &&
    visible === characters.slice(0, 30).join('')
  );
}

export function RichText({
  onClick,
  ...props
}: ComponentProps<typeof EmojiHTML<'div'>>) {
  const dispatch = useAppDispatch();
  const intl = useIntl();

  const handleClick: MouseEventHandler<HTMLDivElement> = (event) => {
    onClick?.(event);
    if (
      event.defaultPrevented || event.button !== 0 ||
      event.altKey || event.ctrlKey || event.metaKey || event.shiftKey
    ) return;

    const link = event.target instanceof Element && event.target.closest('a[href]');
    if (!(link instanceof HTMLAnchorElement) || !event.currentTarget.contains(link)) return;
    const url = parseUrl(link.href);
    if (
      !url || (url.protocol !== 'http:' && url.protocol !== 'https:') ||
      url.origin === window.location.origin || showsDestination(link, url) ||
      !link.ownerDocument.querySelector('.modal-root')
    ) return;

    event.preventDefault();
    event.stopPropagation();
    const target = link.target || '_self';
    dispatch(openModal({
      modalType: 'CONFIRM',
      modalProps: {
        title: intl.formatMessage({
          id: 'wxw_external_link.title',
          defaultMessage: 'You are about to visit an external website',
        }),
        message: <strong><bdi dir='ltr'>{url.host}</bdi></strong>,
        extraContent: <p className='wxw-external-link-url' dir='ltr'>{url.href}</p>,
        confirm: intl.formatMessage({
          id: 'wxw_external_link.continue',
          defaultMessage: 'Continue to website',
        }),
        noFocusButton: true,
        onConfirm: () => {
          window.open(url.href, target, 'noopener,noreferrer');
        },
      },
    }));
  };
  return <EmojiHTML {...props} onClick={handleClick} />;
}
