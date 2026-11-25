import { initialState } from 'mastodon/initial_state';

const standardFormats: Record<string, string> = {
  plain: 'text/plain',
  markdown: 'text/markdown',
  html: 'text/html',
};

export const postFormats = initialState?.compose.post_formats ?? standardFormats;

export function wxwContentType(format: string): string {
  return postFormats[format] ?? 'text/plain';
}

export function wxwFormatFromSource(text: string, contentType: string) {
  const format = Object.keys(postFormats).find((key) => postFormats[key] === contentType);
  return { text, format: format ?? 'plain' };
}
