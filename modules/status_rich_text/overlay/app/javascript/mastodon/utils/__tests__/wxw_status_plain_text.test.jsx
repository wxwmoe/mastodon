import { createIntl } from 'react-intl';

import { configureStore } from '@reduxjs/toolkit';
import { fromJS } from 'immutable';
import { Provider } from 'react-redux';
import { afterEach, expect, it } from 'vitest';

import {
  normalizeStatus as normalizeLegacyStatus,
  searchTextFromRawStatus,
} from '@/mastodon/actions/importer/normalizer';
import { normalizeStatus } from '@/mastodon/actions/importer/statuses';
import { textForScreenReader } from '@/mastodon/components/status';
import { useTextForScreenReader } from '@/mastodon/components/status/hooks';
import { reducerWithInitialState } from '@/mastodon/reducers';
import {
  accountFactoryImmutable,
  statusFactoryAPI,
} from '@/testing/factories';
import { cleanup, render } from '@/testing/rendering';

afterEach(cleanup);

const content = '<h2>One &amp; two</h2><p>A <b>:cat:</b><br>B</p><pre>  C\n D</pre>';
const plainContent = 'One & two\nA :cat:\nB\n  C\n D';

it('indexes the rendered body and preserves literal text in the other fields', () => {
  const status = statusFactoryAPI({
    content,
    spoiler_text: 'Warning <b> &amp;',
    poll: { id: '2', options: [{ title: '<i>Choice</i>' }] },
    media_attachments: [{ description: 'Photo &lt;bird&gt;' }],
  });
  const expected = [
    status.spoiler_text,
    plainContent,
    status.poll.options[0].title,
    status.media_attachments[0].description,
  ].join('\n\n');

  expect(searchTextFromRawStatus(status)).toBe(expected);
  expect(normalizeLegacyStatus(status, null, {}).search_index).toBe(expected);
  expect(normalizeStatus(status).search_index).toBe(expected);
});

it('keeps a content warning searchable and readable when it becomes the body', () => {
  const status = statusFactoryAPI({ content: '', spoiler_text: '<literal> &amp;' });

  for (const normalized of [normalizeLegacyStatus(status, null, {}), normalizeStatus(status)]) {
    expect(normalized.search_index).toBe(status.spoiler_text);
    expect(normalized.contentHtml).toBe('&lt;literal&gt; &amp;amp;');
  }
});

function ScreenReaderLabel({ id }) {
  return <span>{useTextForScreenReader({ statusId: id })}</span>;
}

it.each([false, true])('reads the same rich-text boundaries in both layouts (translation: %s)', (translated) => {
  const status = statusFactoryAPI({ content: translated ? 'Original' : content });
  const normalized = normalizeStatus(status);
  if (translated) normalized.translation = { contentHtml: content };
  const intl = createIntl({ locale: 'en' });
  const legacyLabel = textForScreenReader({
    intl,
    status: fromJS({ ...normalized, account: status.account }),
  });
  const store = configureStore({
    reducer: reducerWithInitialState({
      accounts: { [status.account.id]: accountFactoryImmutable(status.account) },
      statuses: { [status.id]: fromJS(normalized) },
    }),
  });
  const { container } = render(
    <Provider store={store}>
      <ScreenReaderLabel id={status.id} />
    </Provider>,
  );

  expect(legacyLabel).toContain(plainContent);
  expect(container.textContent).toBe(legacyLabel);
});
