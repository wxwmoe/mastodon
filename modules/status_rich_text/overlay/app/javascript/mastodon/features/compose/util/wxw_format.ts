import { defineMessages } from 'react-intl';
import type { IntlShape } from 'react-intl';

import { initialState } from 'mastodon/initial_state';

const standardFormats: Record<string, string> = {
  plain: 'text/plain',
  markdown: 'text/markdown',
  html: 'text/html',
};

export const postFormats = initialState?.compose.post_formats ?? standardFormats;

const messages = defineMessages({
  plain: { id: 'compose.format.plain', defaultMessage: 'Plain text' },
  markdown: { id: 'compose.format.markdown', defaultMessage: 'Markdown' },
  html: { id: 'compose.format.html', defaultMessage: 'HTML' },
});

export function formatOptions(intl: IntlShape, available = Object.keys(postFormats)) {
  return [
    { value: 'plain', text: intl.formatMessage(messages.plain) },
    { value: 'mfm', text: 'Misskey MFM', shortText: 'MFM' },
    { value: 'markdown', text: intl.formatMessage(messages.markdown), shortText: 'MD' },
    { value: 'html', text: intl.formatMessage(messages.html) },
  ].filter(({ value }) => available.includes(value));
}

export function wxwContentType(format: string): string {
  return postFormats[format] ?? 'text/plain';
}

export function wxwFormatFromSource(text: string, contentType: string) {
  const format = Object.keys(postFormats).find((key) => postFormats[key] === contentType);
  return { text, format: format ?? 'plain' };
}
