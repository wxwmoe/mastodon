import { IntlProvider } from 'react-intl';

import { cleanup, render, screen } from '@testing-library/react';
import { afterEach, expect, it } from 'vitest';

import type { StatusVisibility } from '@/mastodon/api_types/statuses';
import messages from '@/mastodon/locales/zh-CN.json';

import { VisibilityIcon } from '../visibility_icon';

afterEach(cleanup);

it('shows both audiences on hover and to screen readers', () => {
  render(
    <IntlProvider locale='zh-CN' messages={messages}>
      <VisibilityIcon visibility='public' remoteVisibility='direct' />
    </IntlProvider>,
  );

  const label = '公开，外站仅提及';
  const icon = screen.getByRole('img', { name: label });
  expect(icon.closest('span[title]')?.getAttribute('title')).toBe(label);
});

it.each<[StatusVisibility, StatusVisibility | undefined, string]>([
  ['public', undefined, '公开'],
  ['private', 'public', messages['privacy.private.short']],
])(
  'keeps the native %s icon for a %s override',
  (visibility, remoteVisibility, label) => {
    render(
      <IntlProvider locale='zh-CN' messages={messages}>
        <VisibilityIcon
          visibility={visibility}
          remoteVisibility={remoteVisibility}
        />
      </IntlProvider>,
    );

    expect(
      screen.getByRole('img', { name: label }).closest('span[title]'),
    ).toBeNull();
  },
);
